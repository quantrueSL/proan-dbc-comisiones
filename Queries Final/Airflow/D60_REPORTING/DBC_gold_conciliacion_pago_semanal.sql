-- =============================================================================
-- INCREMENTAL · DBC_gold_conciliacion_pago_semanal
-- -----------------------------------------------------------------------------
-- Lógica de negocio completa en ../../Historico/D60_REPORTING/DBC_gold_conciliacion_pago_semanal.sql
-- -- este archivo SOLO añade el patrón de refresco diario.
--
-- ALCANCE: últimos 12 meses completos de `periodo`. Mismo valor de
-- `ventana_desde` que en los otros seis archivos de esta rama: si una gold usa
-- ventana más corta que su silver, conserva filas que la silver ya no tiene.
--
-- ORDEN EN EL DAG: Despues de DBC_comisiones_calculadas_cobro.
--
-- LA VENTANA VA SOBRE `periodo`, no sobre una fecha de factura: esta tabla se
-- particiona por el periodo de pago al comisionista, que sale del texto de
-- BSAK. `p.desde` es esa columna antes de renombrarse en el SELECT final.
--
-- Este INSERT es POSICIONAL. El orden es:
--   sociedad, comisionista_id, comisionista, division_code, periodo, periodo_fin,
--   pago_real, comision_calculada, diferencia, diff_pct
-- y tiene que coincidir con el esquema que crea el gemelo. Si falla con
-- "Inserted row has wrong column count", la tabla tiene un esquema viejo: hay
-- que recrearla con la versión completa.
-- =============================================================================

DECLARE ventana_desde DATE DEFAULT DATE_TRUNC(DATE_SUB(CURRENT_DATE(), INTERVAL 12 MONTH), MONTH);

DELETE FROM `proan-quantrue.D60_REPORTING.DBC_gold_conciliacion_pago_semanal`
WHERE periodo >= ventana_desde;

INSERT INTO `proan-quantrue.D60_REPORTING.DBC_gold_conciliacion_pago_semanal`
WITH bsak_crudo AS (
  -- Recarga completa hasta el 29-sep (ver cabecera del histórico).
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR, BUZEI
  FROM `proan-quantrue.D00_SANDBOX.proan_BSAK_20260929`
  UNION ALL
  -- Pagos posteriores a la recarga: todas las fotos diarias desde ese día.
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR, BUZEI
  FROM `proan-quantrue.D00_SANDBOX.RT_BSAK_*`
  WHERE _TABLE_SUFFIX >= '20260929' AND BUDAT > '20260929'
  UNION ALL
  -- La tabla viva, mismo corte.
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR, BUZEI
  FROM `proan-quantrue.D00_SANDBOX.RT_BSAK`
  WHERE BUDAT > '20260929'
),
-- Una copia por BUKRS+GJAHR+BELNR+BUZEI (la llave de una línea contable): la
-- recarga trae cada documento repetido y las fotos RT se solapan entre sí.
bsak AS (
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR
  FROM bsak_crudo
  QUALIFY ROW_NUMBER() OVER (PARTITION BY BUKRS, GJAHR, BELNR, BUZEI ORDER BY BUDAT, AUGBL, SGTXT DESC) = 1   -- desempate fijo (2026-11-12): sin él, copias con distinta compensación/texto salían al azar
),
-- Compensaciones que incluyen una transferencia real (KZ). Una factura de
-- comisión cerrada sin KZ (contra YE/AB) es una cancelación, no un pago:
-- 92 en 2026 (~$5M), p.ej. PAN 25-31 jul registrada dos veces (2026-10-05).
compensado_con_pago AS (
  SELECT DISTINCT BUKRS, LIFNR, AUGBL FROM bsak WHERE BLART = 'KZ'
),
-- Pagos KZ REVERSADOS en SAP (2026-11-12, por si acaso): `bkpf.STBLG` trae el documento que reversó el pago. Una
-- factura compensada por un KZ reversado nunca se pagó. Hoy no cambia ningún número (al reversarse, SAP deja la
-- factura compensada por el documento de anulación AB, que no es KZ, y la regla de arriba ya la excluye); cubre
-- el caso de una copia vieja de la factura (de antes del reverso), como el 5100175458 de PAN del 14-ago ($1,525).
kz_reversado AS (
  SELECT DISTINCT BUKRS_company_code AS bukrs, BELNR_account_document_number AS belnr, GJAHR_fiscal_year AS gjahr
  FROM `proan-quantrue.D30_INTEGRATION.bkpf_account_document_header`
  WHERE BLART_document_type = 'KZ' AND BUKRS_company_code IN ('DBC', 'PAN')
    AND NULLIF(TRIM(STBLG_reverse_document_number), '') IS NOT NULL
    AND TRIM(STBLG_reverse_document_number) != '0000000000'
),
pago_real AS (
  -- BLART='RE' es el lado con el texto real; el otro lado (KZ) trae SGTXT vacío.
  --
  -- DBC y PAN escriben el periodo distinto, así que cada uno tiene su propio
  -- patrón, sin anclar al inicio del texto (más flexible a variaciones):
  --   DBC: "COMISION HUEVO 25-30 ABRIL"          -- rango con guion
  --   PAN: "COMISIONES DEL 01 AL 09 DE ENERO..."  -- rango con "AL", sin
  --        decir división (PAN solo opera huevo, confirmado con
  --        `proan_ZTSD_OV_COM_H_20260829`: su tarifa es 100% huevo).
  -- Medido 2026-09-08: el patrón de PAN captura 885 de 925 líneas 'COMISION'
  -- ($69,95M de $71,1M) -- lo que queda fuera son otros conceptos genuinos
  -- (colocación de producto, transferencia bancaria, "servicio de
  -- distribuidores"), no variantes del mismo formato.
  --
  -- El grupo capturado de mes exige 3+ letras (`{3,}`, no `+`): sin eso, un
  -- texto sin mes como "...DEL 2026" hace que el regex de PAN retroceda
  -- sobre "DEL?" y capture la "L" suelta como si fuera el mes -- con `{3,}`
  -- ese caso da NULL de verdad (todos los meses en español tienen 4+
  -- letras), y se puede distinguir "no hay mes" de "hay un mes real".
  SELECT
    BUKRS AS sociedad,
    LIFNR,
    CASE
      -- Error de texto (cliente, 13-oct): "COMISION CROQUETA 14-20 FEBRERO" de Agustín y César es Huevo.
      WHEN BUKRS = 'DBC' AND GJAHR = '2026' AND BELNR IN ('5100002986', '5100002934') THEN 'H'
      WHEN BUKRS = 'PAN' THEN 'H'
      ELSE CASE REGEXP_EXTRACT(UPPER(SGTXT), r'^COMISION(?:ES)?\s+(?:DE\s+)?([A-ZÑ]+)')
        WHEN 'HUEVO'    THEN 'H'
        WHEN 'VUALA'    THEN 'BO'
        WHEN 'CROQUETA' THEN 'IA'
        WHEN 'LECHE'    THEN 'L'
      END
    END AS division,
    CAST(CASE WHEN BUKRS = 'PAN'
      THEN REGEXP_EXTRACT(UPPER(SGTXT), r'(\d{1,2})\s*AL\s*\d{1,2}\s*DEL?\s*[A-ZÑ]+')
      ELSE REGEXP_EXTRACT(UPPER(SGTXT), r'(\d{1,2})\s*-\s*\d{1,2}\s*[A-ZÑ]+')
    END AS INT64) AS dia_ini,
    CAST(CASE WHEN BUKRS = 'PAN'
      THEN REGEXP_EXTRACT(UPPER(SGTXT), r'\d{1,2}\s*AL\s*(\d{1,2})\s*DEL?\s*[A-ZÑ]+')
      ELSE REGEXP_EXTRACT(UPPER(SGTXT), r'\d{1,2}\s*-\s*(\d{1,2})\s*[A-ZÑ]+')
    END AS INT64) AS dia_fin,
    CASE WHEN BUKRS = 'PAN'
      THEN REGEXP_EXTRACT(UPPER(SGTXT), r'\d{1,2}\s*AL\s*\d{1,2}\s*DEL?\s*([A-ZÑ]{3,})')
      ELSE REGEXP_EXTRACT(UPPER(SGTXT), r'\d{1,2}\s*-\s*\d{1,2}\s*([A-ZÑ]{3,})')
    END AS mes_txt,
    -- PAN casi siempre trae el año en el propio texto ("DEL 2026"); si algún
    -- día no lo trae, se usa el año del pago (BUDAT) como respaldo. DBC nunca
    -- se toca aquí (su texto no trae año) -- explícito por sociedad para no
    -- arriesgar el año por un 4-dígitos suelto que apareciera en su SGTXT.
    CASE WHEN BUKRS = 'PAN'
      THEN COALESCE(
        SAFE_CAST(REGEXP_EXTRACT(UPPER(SGTXT), r'(\d{4})') AS INT64),
        CAST(SUBSTR(BUDAT, 1, 4) AS INT64)
      )
      ELSE CAST(SUBSTR(BUDAT, 1, 4) AS INT64)
    END AS anio_pago,
    -- Respaldo para cuando el texto no nombra el mes -- ver `periodo` abajo.
    CAST(SUBSTR(BUDAT, 5, 2) AS INT64) AS mes_budat,
    -- Base antes de IVA/retenciones; si viene en 0, se deduce del neto (ver cabecera del histórico).
    IF(QSSHB <> 0, QSSHB, ROUND(DMBTR / 1.0533, 2)) AS pagado,
    -- Para el respaldo de pagos sin periodo en el texto (ver `sin_periodo`).
    BUDAT AS budat,
    UPPER(SGTXT) AS sgtxt_up,
    BELNR AS belnr,
    GJAHR AS gjahr
  FROM bsak
  WHERE BUKRS IN ('DBC', 'PAN') AND BLART = 'RE' AND UPPER(SGTXT) LIKE '%COMISION%'
    AND EXISTS (SELECT 1 FROM compensado_con_pago k
                WHERE k.BUKRS = bsak.BUKRS AND k.LIFNR = bsak.LIFNR AND k.AUGBL = bsak.AUGBL)
    AND NOT EXISTS (SELECT 1 FROM kz_reversado r
                    WHERE r.bukrs = bsak.BUKRS AND r.belnr = bsak.AUGBL AND r.gjahr = SUBSTR(bsak.AUGDT, 1, 4))
),
periodo AS (
  -- El año sale del BUDAT del pago; diciembre pagado en enero es del año
  -- anterior (se compara contra `mes_efectivo` ya resuelto, no contra el
  -- texto crudo, para que también aplique si algún día el mes inferido por
  -- BUDAT resulta ser diciembre).
  SELECT
    sociedad, LIFNR, division, pagado,
    DATE(IF(mes_efectivo = 12 AND anio_pago > 2025, anio_pago - 1, anio_pago),
      mes_efectivo, dia_ini) AS desde,
    DATE(IF(mes_efectivo = 12 AND anio_pago > 2025, anio_pago - 1, anio_pago),
      mes_efectivo, dia_fin) AS hasta
  FROM (
    SELECT
      *,
      COALESCE(
        CASE mes_txt
          WHEN 'ENERO' THEN 1 WHEN 'FEBRERO' THEN 2 WHEN 'MARZO' THEN 3
          WHEN 'ABRIL' THEN 4 WHEN 'MAYO' THEN 5 WHEN 'JUNIO' THEN 6
          WHEN 'JULIO' THEN 7 WHEN 'AGOSTO' THEN 8 WHEN 'SEPTIEMBRE' THEN 9
          WHEN 'OCTUBRE' THEN 10 WHEN 'NOVIEMBRE' THEN 11 WHEN 'DICIEMBRE' THEN 12
          -- Typos reales confirmados en el texto (2026-09-09) -- no se
          -- adivina cualquier variante, solo estas dos vistas de verdad:
          WHEN 'ABRL' THEN 4  -- PAN, "...DE ABRL DEL 2026" (14 filas, $1.48M)
          WHEN 'JUNI' THEN 6  -- DBC, "...SEMANA 01-05 JUNI" (19 filas, $473,914)
        END,
        -- El texto no nombra el mes pero sí trae el rango de días -- se
        -- infiere del mes de BUDAT. Ver el porqué y el caso real en la
        -- cabecera del archivo.
        IF(dia_ini IS NOT NULL AND dia_fin IS NOT NULL, mes_budat, NULL)
      ) AS mes_efectivo
    FROM pago_real
  )
  WHERE division IS NOT NULL AND dia_ini IS NOT NULL
    AND dia_fin IS NOT NULL AND mes_efectivo IS NOT NULL
),
-- Filas donde ni el mes ni su inferencia por BUDAT resuelven nada (texto sin
-- ninguna fecha reconocible, ver la cabecera) dan `desde`/`hasta` NULL -- se
-- excluyen aquí, no se adivina más allá de lo ya descrito arriba.
periodo_valido AS (
  SELECT * FROM periodo WHERE desde IS NOT NULL
),
-- RESPALDO PARA PAGOS SIN PERIODO EN EL TEXTO (2026-11-12, decidido con Silvana; medido en
-- `data/notas/analisis_diferencia_pagado_calculado_2026-11-12.md`): "COMISION HUEVO", "COMISION VUALA",
-- "COMISION POR COLOCACION...", etc. no traen rango de días y antes se descartaban (~$1.14M ene-oct).
-- Regla: el periodo es el que TERMINÓ el viernes anterior al BUDAT del pago, con el calendario de cortes de
-- `dm_DBC_periodo_pago` (un periodo que cruza de mes se corta en el último día del mes; el primero del mes
-- nuevo arranca el día 1). Validada sobre pagos con periodo en el texto: acierta 95.4% DBC y 97.6% PAN.
-- Dos excepciones puntuales, con el RANGO COMPLETO en una sola fila (el pago cubre varias semanas):
--   - "COMISION LECHE SEMANA ENERO - FEBRERO" (28 pagos, $248K, pagados en marzo): 01-ene a fin de feb.
--   - Diagonales "06/12 AL 20/02/26" (OROL, $86K): del 06-dic al 20-feb.
-- GUARDA: el JOIN final con `oficina_lifnr` descarta a quien no sea comisionista de esa sociedad+división en
-- `dm_DBC_comisionista` (p.ej. PAN 0000004566 y 0000012823, pagos de servicios con texto "COMISION").
-- Se excluyen además los textos de comisión BANCARIA (transferencia / USD / internacional).
-- Un pago que acumula varias semanas sin avisarlo en el texto (Agustín Jaimes Huevo, 15-may, $153K = 01 a 22 de
-- mayo) se resuelve con la orden de compra (`po_rango`, abajo). LÍMITE: si no hay posición o su texto no trae
-- periodo, queda UNA sola semana del calendario (acierta el mes, no la semana).
sin_periodo_cal AS (
  SELECT
    sociedad, LIFNR, division, pagado, belnr, gjahr,
    REGEXP_CONTAINS(sgtxt_up, r'ENERO\s*-\s*FEBRERO') OR diag AS excepcion,
    CASE
      WHEN REGEXP_CONTAINS(sgtxt_up, r'ENERO\s*-\s*FEBRERO') THEN DATE(EXTRACT(YEAR FROM b), 1, 1)
      WHEN diag THEN DATE(2000 + SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'AL\s*\d{1,2}/\d{1,2}/(\d{2})') AS INT64)
        - IF(SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'\d{1,2}/(\d{1,2})\s*AL') AS INT64)
             > SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'AL\s*\d{1,2}/(\d{1,2})/') AS INT64), 1, 0),
        SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'\d{1,2}/(\d{1,2})\s*AL') AS INT64),
        SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'(\d{1,2})/\d{1,2}\s*AL') AS INT64))
      WHEN DATE_TRUNC(sabado, MONTH) != DATE_TRUNC(viernes, MONTH) THEN sabado
      WHEN DATE_TRUNC(DATE_SUB(sabado, INTERVAL 7 DAY), MONTH) != DATE_TRUNC(DATE_SUB(sabado, INTERVAL 1 DAY), MONTH)
        THEN DATE_TRUNC(sabado, MONTH)
      ELSE sabado
    END AS desde,
    CASE
      WHEN REGEXP_CONTAINS(sgtxt_up, r'ENERO\s*-\s*FEBRERO') THEN LAST_DAY(DATE(EXTRACT(YEAR FROM b), 2, 1))
      WHEN diag THEN DATE(2000 + SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'AL\s*\d{1,2}/\d{1,2}/(\d{2})') AS INT64),
        SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'AL\s*\d{1,2}/(\d{1,2})/') AS INT64),
        SAFE_CAST(REGEXP_EXTRACT(sgtxt_up, r'AL\s*(\d{1,2})/') AS INT64))
      WHEN DATE_TRUNC(sabado, MONTH) != DATE_TRUNC(viernes, MONTH) THEN LAST_DAY(sabado)
      ELSE viernes
    END AS hasta
  FROM (
    SELECT
      *,
      DATE_SUB(viernes, INTERVAL 6 DAY) AS sabado
    FROM (
      SELECT
        *,
        REGEXP_CONTAINS(sgtxt_up, r'\d{1,2}/\d{1,2}\s*AL\s*\d{1,2}/\d{1,2}/\d{2}') AS diag,
        -- Viernes anterior al pago (si el pago cae en viernes, el de la semana anterior).
        DATE_SUB(b, INTERVAL IF(MOD(EXTRACT(DAYOFWEEK FROM b) - 6 + 7, 7) = 0, 7,
                                MOD(EXTRACT(DAYOFWEEK FROM b) - 6 + 7, 7)) DAY) AS viernes
      FROM (SELECT *, PARSE_DATE('%Y%m%d', budat) AS b FROM pago_real)
    )
  )
  WHERE division IS NOT NULL
    AND (dia_ini IS NULL OR dia_fin IS NULL)
    AND NOT REGEXP_CONTAINS(sgtxt_up, r'TRANSFERENCIA|INTERNACIONAL|USD|BANCARI')
),
-- ORDEN DE COMPRA (2026-11-12): cada pago RE de comisión nace de una factura MIRO que apunta a una posición de
-- una orden de compra (BSAK RE -> `bkpf_account_document_header.AWKEY` = doc MIRO + año -> `sap_ekbe` VGABE='2'
-- -> `sap_purchasing_orders`). En DBC hay una orden por comisionista+división+año y una posición por pago.
-- Sirve para dos cosas, solo en los pagos sin periodo en el texto:
--   1. División: si el texto de la posición dice otra ("COMISION CROQUETA") que el del pago ("COMISION HUEVO").
--   2. Semanas seguidas: el texto de la posición trae un periodo, pero es un rótulo (el lote de Agustín del
--      15-may dice "01-08 MAYO" y cubre 01 a 22). El rango real es del inicio de ese rótulo hasta el día
--      anterior al siguiente periodo LEGIBLE de las demás posiciones de esa orden (aquí: 23-30 MAYO).
-- Si no hay posición, o el texto de la posición no trae periodo, o el rango es raro (>70 días), se queda con el
-- calendario de `sin_periodo_cal`. Siempre con BUKRS: el BELNR se repite entre sociedades.
po_pago AS (
  SELECT sociedad, belnr, gjahr, ebeln, ebelp FROM (
    SELECT c.sociedad, c.belnr, c.gjahr, e.ebeln, e.ebelp,
      ROW_NUMBER() OVER (PARTITION BY c.sociedad, c.belnr, c.gjahr ORDER BY e.wr DESC) AS rn
    FROM (SELECT DISTINCT sociedad, belnr, gjahr FROM sin_periodo_cal WHERE NOT excepcion) c
    JOIN (
      SELECT BUKRS_company_code AS bukrs, BELNR_account_document_number AS belnr, GJAHR_fiscal_year AS gjahr,
        SUBSTR(AWKEY_reference_transaction_code, 1, 10) AS mm_doc, SUBSTR(AWKEY_reference_transaction_code, 11, 4) AS mm_anio
      FROM `proan-quantrue.D30_INTEGRATION.bkpf_account_document_header`
      WHERE AWTYP_reference_transaction = 'RMRP' AND BUKRS_company_code IN ('DBC', 'PAN')
    ) k ON k.bukrs = c.sociedad AND k.belnr = c.belnr AND k.gjahr = c.gjahr
    JOIN (
      SELECT EBELN AS ebeln, EBELP AS ebelp, BELNR AS mm_doc, GJAHR AS mm_anio, SUM(WRBTR) AS wr
      FROM `proan-quantrue.D30_INTEGRATION.sap_ekbe`
      WHERE VGABE = '2'
      GROUP BY 1, 2, 3, 4 HAVING SUM(WRBTR) > 1
    ) e ON e.mm_doc = k.mm_doc AND e.mm_anio = k.mm_anio
  ) WHERE rn = 1
),
-- Todas las posiciones de esas órdenes con el periodo que dice su texto ("... SEMANA 23-30 MAYO"), si lo trae.
po_leidas AS (
  SELECT ebeln, ebelp, t, d1, d2, mes,
    IF(mes IS NOT NULL AND d1 IS NOT NULL, DATE(anio, mes, d1), NULL) AS desde,
    IF(mes IS NOT NULL AND d2 IS NOT NULL, DATE(anio, mes, d2), NULL) AS hasta
  FROM (
    SELECT
      ebeln, ebelp, t,
      SAFE_CAST(REGEXP_EXTRACT(t, r'(\d{1,2})\s*-\s*\d{1,2}\s*[A-ZÑ]{3,}') AS INT64) AS d1,
      SAFE_CAST(REGEXP_EXTRACT(t, r'\d{1,2}\s*-\s*(\d{1,2})\s*[A-ZÑ]{3,}') AS INT64) AS d2,
      CASE REGEXP_EXTRACT(t, r'\d{1,2}\s*-\s*\d{1,2}\s*([A-ZÑ]{3,})')
        WHEN 'ENERO' THEN 1 WHEN 'FEBRERO' THEN 2 WHEN 'MARZO' THEN 3 WHEN 'ABRIL' THEN 4
        WHEN 'MAYO' THEN 5 WHEN 'JUNIO' THEN 6 WHEN 'JULIO' THEN 7 WHEN 'AGOSTO' THEN 8
        WHEN 'SEPTIEMBRE' THEN 9 WHEN 'OCTUBRE' THEN 10 WHEN 'NOVIEMBRE' THEN 11 WHEN 'DICIEMBRE' THEN 12
        WHEN 'ABRL' THEN 4 WHEN 'JUNI' THEN 6
      END AS mes,
      -- El año sale de la creación de la posición; diciembre creado en ene-feb es del año anterior.
      EXTRACT(YEAR FROM creado) - IF(
        REGEXP_EXTRACT(t, r'\d{1,2}\s*-\s*\d{1,2}\s*([A-ZÑ]{3,})') = 'DICIEMBRE' AND EXTRACT(MONTH FROM creado) <= 2, 1, 0) AS anio
    FROM (
      SELECT EBELN_OrdenCompra AS ebeln, EBELP_Posicion AS ebelp, UPPER(TXZ01_TextoBreve) AS t,
        CREATIONDATE_FechaCreacion AS creado
      FROM `proan-quantrue.D30_INTEGRATION.sap_purchasing_orders`
      WHERE EBELN_OrdenCompra IN (SELECT ebeln FROM po_pago)
    )
  )
),
-- Por pago: su posición, el periodo de su rótulo y el siguiente periodo legible de OTRAS posiciones de la orden.
po_rango AS (
  SELECT pp.sociedad, pp.belnr, pp.gjahr, ANY_VALUE(own.t) AS t_pos,
    ANY_VALUE(own.desde) AS p_desde, ANY_VALUE(own.hasta) AS p_hasta, MIN(o.desde) AS sig_desde
  FROM po_pago pp
  JOIN po_leidas own ON own.ebeln = pp.ebeln AND own.ebelp = pp.ebelp
  LEFT JOIN po_leidas o ON o.ebeln = pp.ebeln AND o.ebelp != pp.ebelp AND o.desde > own.desde
  GROUP BY pp.sociedad, pp.belnr, pp.gjahr
),
sin_periodo AS (
  SELECT
    c.sociedad, c.LIFNR, c.pagado,
    -- División de la orden de compra si el texto de la posición nombra una (solo DBC; PAN siempre es huevo).
    IF(c.sociedad = 'DBC',
      COALESCE(CASE REGEXP_EXTRACT(r.t_pos, r'^COMISION(?:ES)?\s+(?:DE\s+)?([A-ZÑ]+)')
        WHEN 'HUEVO' THEN 'H' WHEN 'VUALA' THEN 'BO' WHEN 'CROQUETA' THEN 'IA' WHEN 'LECHE' THEN 'L' END, c.division),
      c.division) AS division,
    IF(rango_ok, r.p_desde, c.desde) AS desde,
    IF(rango_ok, rango_hasta, c.hasta) AS hasta
  FROM (
    SELECT *, COALESCE(DATE_SUB(sig_desde, INTERVAL 1 DAY), p_hasta) AS rango_hasta,
      p_desde IS NOT NULL AND COALESCE(DATE_SUB(sig_desde, INTERVAL 1 DAY), p_hasta) IS NOT NULL
        AND COALESCE(DATE_SUB(sig_desde, INTERVAL 1 DAY), p_hasta) >= p_desde
        AND DATE_DIFF(COALESCE(DATE_SUB(sig_desde, INTERVAL 1 DAY), p_hasta), p_desde, DAY) <= 70 AS rango_ok
    FROM po_rango
  ) r
  RIGHT JOIN sin_periodo_cal c
    ON c.sociedad = r.sociedad AND c.belnr = r.belnr AND c.gjahr = r.gjahr AND NOT c.excepcion
),
-- Un renglón por sociedad × comisionista × división × periodo (suma
-- correcciones si las hay).
pago AS (
  SELECT sociedad, LIFNR, division, desde, hasta, SUM(pagado) AS pagado
  FROM (
    SELECT sociedad, LIFNR, division, pagado, desde, hasta FROM periodo_valido
    UNION ALL
    SELECT sociedad, LIFNR, division, pagado, desde, hasta FROM sin_periodo WHERE desde IS NOT NULL
  )
  GROUP BY sociedad, LIFNR, division, desde, hasta
),
-- EL PUENTE, por ID, sociedad Y DIVISIÓN (2026-09-09, corregido): BSAK ya
-- trae la división en el propio texto del pago (o hardcodeada 'H' para PAN),
-- así que se usa siempre para resolver la oficina -- antes se ignoraba
-- cuando una oficina tenía un solo comisionista sin importar la división
-- (comodín NULL), lo que dejaba pasar una división que `DBC_dim_comisionista`
-- nunca le asignó de verdad a esa oficina. Medido: exigir división siempre da
-- 406 combinaciones válidas de (sociedad, oficina, división), más finas que
-- las 176 del diseño anterior (170 comodín + 6 con división) -- no es que
-- sobre cobertura, es que antes una sola fila "vale para toda la oficina"
-- ahora se reparte explícita por división.
--
-- SIGUE EN DOS PASOS a propósito, no por la división: un mismo comisionista
-- cubre VARIAS oficinas dentro de la misma división -- es lo normal, no la
-- excepción (129 combinaciones sociedad+LIFNR+división con 2 a 5 oficinas
-- cada una, ej. Edgardo Trujillo cubre 5 oficinas en Huevo). El JOIN de
-- abajo hace fan-out a propósito por `o.lifnr = p.LIFNR`: suma la comisión de
-- TODAS las oficinas que ese comisionista cubre en esa división, no solo una.
-- Nombre canónico por `dm_vendors` (2026-09-10, ver `v1_comision_dbc_gold_v2.sql`
-- para el porqué y las cifras de cobertura): el LIFNR ya es la llave, esto solo
-- corrige el texto que se enseña, que hoy discrepa entre la hoja de DBC y la de
-- PAN para la misma persona.
cod AS (
  SELECT
    c.sociedad, LPAD(TRIM(c.persona_cod), 10, '0') AS lifnr, c.oficina, c.division,
    COALESCE(v.razon_social, c.persona) AS persona
  FROM `proan-quantrue.D20_DIMENSION.dm_DBC_comisionista` c
  LEFT JOIN (
    SELECT id_proveedor, ANY_VALUE(razon_social) AS razon_social
    FROM `proan-quantrue.D20_DIMENSION.dm_vendors`
    GROUP BY id_proveedor
  ) v ON v.id_proveedor = LPAD(TRIM(c.persona_cod), 10, '0')
  WHERE NULLIF(TRIM(c.persona_cod), '') IS NOT NULL AND NULLIF(TRIM(c.oficina), '') IS NOT NULL
  UNION ALL
  -- Administradores (cliente, 13-oct): cobran sobre la venta de otros comisionistas, sin oficina
  -- propia. Una oficina ficticia por persona para que sus pagos entren en todas sus divisiones.
  SELECT a.sociedad, a.lifnr, CONCAT('ADMIN-', a.lifnr), a.division, v.razon_social
  FROM UNNEST([
    STRUCT('DBC' AS sociedad, '0000014917' AS lifnr, 'H' AS division), ('DBC', '0000014917', 'IA'),
    ('DBC', '0000014917', 'BO'), ('DBC', '0000014917', 'L'), ('PAN', '0000014917', 'H'),
    ('DBC', '0000016385', 'H'), ('DBC', '0000016385', 'IA'), ('DBC', '0000016385', 'BO'),
    ('DBC', '0000016385', 'L'), ('PAN', '0000016385', 'H')]) a
  LEFT JOIN (
    SELECT id_proveedor, ANY_VALUE(razon_social) AS razon_social
    FROM `proan-quantrue.D20_DIMENSION.dm_vendors`
    GROUP BY id_proveedor
  ) v ON v.id_proveedor = a.lifnr
),
-- `cod.lifnr` va calificado en el HAVING a propósito: sin el prefijo, BigQuery
-- resuelve `lifnr` al alias de abajo (ANY_VALUE) y falla por agregar un agregado.
-- Si dos códigos distintos comparten oficina+división (los 3 casos de OROL),
-- esa combinación queda fuera aquí -- ambigua, no se adivina cuál de los dos.
oficina_lifnr AS (
  SELECT sociedad, oficina, division, ANY_VALUE(cod.lifnr) AS lifnr, ANY_VALUE(persona) AS persona
  FROM cod GROUP BY sociedad, oficina, division HAVING COUNT(DISTINCT cod.lifnr) = 1
)
SELECT
  p.sociedad,
  p.LIFNR                                                  AS comisionista_id,
  ANY_VALUE(o.persona)                                     AS comisionista,
  p.division                                               AS division_code,
  p.desde                                                  AS periodo,
  p.hasta                                                  AS periodo_fin,
  ANY_VALUE(p.pagado)                                      AS pago_real,
  ROUND(SUM(c.comision_mxn), 2)                            AS comision_calculada,
  ROUND(SUM(c.comision_mxn) - ANY_VALUE(p.pagado), 2)      AS diferencia,
  ROUND(100 * SAFE_DIVIDE(SUM(c.comision_mxn) - ANY_VALUE(p.pagado), ANY_VALUE(p.pagado)), 1) AS diff_pct
FROM pago p
JOIN oficina_lifnr o
  ON o.sociedad = p.sociedad AND o.lifnr = p.LIFNR AND o.division = p.division
LEFT JOIN `proan-quantrue.D50_AGGREGATE.DBC_comisiones_calculadas_cobro` c
       ON c.bukrs           = p.sociedad
      AND c.oficina_ventas  = o.oficina
      AND c.division        = p.division
      AND c.fecha_cobro BETWEEN p.desde AND p.hasta   -- fecha de cobro, ver cabecera del histórico
WHERE p.desde >= ventana_desde   -- <- alcance incremental
GROUP BY p.sociedad, p.LIFNR, p.division, p.desde, p.hasta;

ASSERT (
  SELECT COUNT(*) FROM `proan-quantrue.D60_REPORTING.DBC_gold_conciliacion_pago_semanal`
  WHERE periodo >= ventana_desde
) > 0 AS 'DBC_gold_conciliacion_pago_semanal: la ventana quedó vacía tras el refresco';
