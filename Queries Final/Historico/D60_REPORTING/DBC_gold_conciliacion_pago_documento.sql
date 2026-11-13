-- =============================================================================
-- Conciliación por cortes — un renglón por documento de pago de comisión (BSAK)
-- =============================================================================
-- Base de la pestaña nueva de conciliación por cortes. A diferencia de
-- `DBC_gold_conciliacion_pago_semanal` (una fila por sociedad × comisionista ×
-- división × periodo, con el calculado ya unido), esta tabla NO calcula nada:
-- solo identifica cada pago por su documento. El calculado se suma después, en
-- el motor, sobre la ventana que haya decidido el usuario.
--
-- LLAVE: `doc_id` = BUKRS|GJAHR|BELNR del documento de factura de comisión
-- (BLART = 'RE'). Medido 2026-10-14 sobre 5,060 documentos: cada uno tiene 1
-- línea, 1 texto y 1 compensación, así que es 1 a 1 con un periodo. La
-- compensación (`augbl`) NO sirve de llave: una transferencia agrupa 2-3
-- facturas de periodos o divisiones distintos (196 de 4,862 compensaciones).
-- El texto (`texto`) ya NO es llave: solo propone la ventana por defecto
-- (`desde_texto`, `hasta_texto`); lo que el usuario ajuste en la pantalla se
-- guarda contra `doc_id`, así que sobrevive a cualquier cambio de redacción.
--
-- VENTANA POR DEFECTO: sale del texto con la misma lógica que
-- `DBC_gold_conciliacion_pago_semanal` (ver su cabecera para los patrones de
-- DBC y PAN, el mes inferido por BUDAT y los dos typos reconocidos). Dos
-- diferencias a propósito:
--   - Los documentos cuya ventana no se puede leer (texto sin fecha o sin
--     división reconocible, 59 de 5,060 ≈ $1.6M) NO se descartan: salen con
--     `ventana_valida = FALSE` para que la pantalla los muestre como "pago sin
--     ventana" y la persona fije inicio y fin.
--   - `SAFE.DATE` en vez de `DATE`: un día imposible ("31 ABRIL") deja la fila
--     con ventana inválida en lugar de tumbar toda la carga.
--
-- UN PAGO DE PANTALLA PUEDE SER VARIOS DOCUMENTOS: 39 combinaciones de
-- sociedad × comisionista × división × ventana traen 2 documentos (correcciones,
-- $1.1M). Aquí siguen siendo filas separadas; el motor los agrupa y usa el de
-- menor `doc_id` como identificador del pago.
--
-- PARTICIÓN POR `fecha_pago` (BUDAT de la transferencia KZ), no por la del
-- documento RE: un documento viejo que se compensa hoy entra a BSAK hoy, y la
-- ventana incremental de Airflow tiene que alcanzarlo.
--
-- FUENTE Y FILTROS: idénticos a `pago_semanal` (recarga BSAK 29-sep + fotos RT,
-- deduplicado por llave contable, solo facturas de comisión con KZ real en su
-- compensación; las canceladas contra YE/AB quedan fuera, ver esa cabecera).
-- MONTO: QSSHB (base antes de IVA/retenciones); si viene en 0 se deduce del neto
-- (DMBTR / 1.0533) y `pagado_estimado` queda en TRUE.
-- =============================================================================

CREATE OR REPLACE TABLE `proan-quantrue.D60_REPORTING.DBC_gold_conciliacion_pago_documento`
PARTITION BY fecha_pago
CLUSTER BY sociedad, comisionista_id, division_code
AS
WITH bsak_crudo AS (
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR, BUZEI
  FROM `proan-quantrue.D00_SANDBOX.proan_BSAK_20260929`
  UNION ALL
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR, BUZEI
  FROM `proan-quantrue.D00_SANDBOX.RT_BSAK_*`
  WHERE _TABLE_SUFFIX >= '20260929' AND BUDAT > '20260929'
  UNION ALL
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR, BUZEI
  FROM `proan-quantrue.D00_SANDBOX.RT_BSAK`
  WHERE BUDAT > '20260929'
),
-- Una copia por llave contable (la recarga repite documentos y las fotos RT se solapan).
bsak AS (
  SELECT BUKRS, LIFNR, BUDAT, BLART, SGTXT, DMBTR, QSSHB, AUGBL, AUGDT, GJAHR, BELNR
  FROM bsak_crudo
  QUALIFY ROW_NUMBER() OVER (PARTITION BY BUKRS, GJAHR, BELNR, BUZEI ORDER BY BUDAT, AUGBL, SGTXT DESC) = 1   -- desempate fijo (2026-11-12): sin él, copias con distinta compensación/texto salían al azar
),
-- Transferencias reales: fecha del primer KZ de cada compensación.
pago_kz AS (
  SELECT BUKRS, LIFNR, AUGBL, MIN(BUDAT) AS budat_kz
  FROM bsak WHERE BLART = 'KZ' GROUP BY BUKRS, LIFNR, AUGBL
),
-- Pagos KZ reversados en SAP (2026-11-12, por si acaso; mismo criterio que `pago_semanal`): una factura
-- compensada por un KZ con reverso (`bkpf.STBLG`) nunca se pagó. Hoy no cambia ningún número.
kz_reversado AS (
  SELECT DISTINCT BUKRS_company_code AS bukrs, BELNR_account_document_number AS belnr, GJAHR_fiscal_year AS gjahr
  FROM `proan-quantrue.D30_INTEGRATION.bkpf_account_document_header`
  WHERE BLART_document_type = 'KZ' AND BUKRS_company_code IN ('DBC', 'PAN')
    AND NULLIF(TRIM(STBLG_reverse_document_number), '') IS NOT NULL
    AND TRIM(STBLG_reverse_document_number) != '0000000000'
),
doc AS (
  SELECT
    b.BUKRS AS sociedad,
    CONCAT(b.BUKRS, '|', b.GJAHR, '|', b.BELNR) AS doc_id,
    b.LIFNR AS comisionista_id,
    b.AUGBL AS augbl,
    b.SGTXT AS texto,
    SAFE.PARSE_DATE('%Y%m%d', b.BUDAT) AS fecha_doc,
    SAFE.PARSE_DATE('%Y%m%d', k.budat_kz) AS fecha_pago,
    CASE
      -- Error de texto (cliente, 13-oct): "COMISION CROQUETA 14-20 FEBRERO" de Agustín y César es Huevo.
      WHEN b.BUKRS = 'DBC' AND b.GJAHR = '2026' AND b.BELNR IN ('5100002986', '5100002934') THEN 'H'
      WHEN b.BUKRS = 'PAN' THEN 'H'
      ELSE CASE REGEXP_EXTRACT(UPPER(b.SGTXT), r'^COMISION(?:ES)?\s+([A-ZÑ]+)')
        WHEN 'HUEVO'    THEN 'H'
        WHEN 'VUALA'    THEN 'BO'
        WHEN 'CROQUETA' THEN 'IA'
        WHEN 'LECHE'    THEN 'L'
      END
    END AS division_code,
    CAST(CASE WHEN b.BUKRS = 'PAN'
      THEN REGEXP_EXTRACT(UPPER(b.SGTXT), r'(\d{1,2})\s*AL\s*\d{1,2}\s*DEL?\s*[A-ZÑ]+')
      ELSE REGEXP_EXTRACT(UPPER(b.SGTXT), r'(\d{1,2})\s*-\s*\d{1,2}\s*[A-ZÑ]+')
    END AS INT64) AS dia_ini,
    CAST(CASE WHEN b.BUKRS = 'PAN'
      THEN REGEXP_EXTRACT(UPPER(b.SGTXT), r'\d{1,2}\s*AL\s*(\d{1,2})\s*DEL?\s*[A-ZÑ]+')
      ELSE REGEXP_EXTRACT(UPPER(b.SGTXT), r'\d{1,2}\s*-\s*(\d{1,2})\s*[A-ZÑ]+')
    END AS INT64) AS dia_fin,
    CASE WHEN b.BUKRS = 'PAN'
      THEN REGEXP_EXTRACT(UPPER(b.SGTXT), r'\d{1,2}\s*AL\s*\d{1,2}\s*DEL?\s*([A-ZÑ]{3,})')
      ELSE REGEXP_EXTRACT(UPPER(b.SGTXT), r'\d{1,2}\s*-\s*\d{1,2}\s*([A-ZÑ]{3,})')
    END AS mes_txt,
    CASE WHEN b.BUKRS = 'PAN'
      THEN COALESCE(SAFE_CAST(REGEXP_EXTRACT(UPPER(b.SGTXT), r'(\d{4})') AS INT64), CAST(SUBSTR(b.BUDAT, 1, 4) AS INT64))
      ELSE CAST(SUBSTR(b.BUDAT, 1, 4) AS INT64)
    END AS anio_pago,
    CAST(SUBSTR(b.BUDAT, 5, 2) AS INT64) AS mes_budat,
    CAST(IF(b.QSSHB <> 0, b.QSSHB, ROUND(b.DMBTR / 1.0533, 2)) AS NUMERIC) AS pagado,
    b.QSSHB = 0 AS pagado_estimado
  FROM bsak b
  JOIN pago_kz k ON k.BUKRS = b.BUKRS AND k.LIFNR = b.LIFNR AND k.AUGBL = b.AUGBL
  WHERE b.BUKRS IN ('DBC', 'PAN') AND b.BLART = 'RE' AND UPPER(b.SGTXT) LIKE '%COMISION%'
    AND NOT EXISTS (SELECT 1 FROM kz_reversado r
                    WHERE r.bukrs = b.BUKRS AND r.belnr = b.AUGBL AND r.gjahr = SUBSTR(b.AUGDT, 1, 4))
    -- Dos documentos que el cliente no quiere ver: "COMISION DE LECHE" ($575, 13-mar-2026) y "COMISION RUTA
    -- ESPECIALIZADA CROQUETA" ($5,105, dic-2025). Su texto no sigue el patrón y quedaban sin división ni ventana.
    AND CONCAT(b.BUKRS, '|', b.GJAHR, '|', b.BELNR) NOT IN ('DBC|2026|5100003892', 'DBC|2025|5100019700')
),
doc_mes AS (
  SELECT *,
    COALESCE(
      CASE mes_txt
        WHEN 'ENERO' THEN 1 WHEN 'FEBRERO' THEN 2 WHEN 'MARZO' THEN 3
        WHEN 'ABRIL' THEN 4 WHEN 'MAYO' THEN 5 WHEN 'JUNIO' THEN 6
        WHEN 'JULIO' THEN 7 WHEN 'AGOSTO' THEN 8 WHEN 'SEPTIEMBRE' THEN 9
        WHEN 'OCTUBRE' THEN 10 WHEN 'NOVIEMBRE' THEN 11 WHEN 'DICIEMBRE' THEN 12
        WHEN 'ABRL' THEN 4  -- typo real, PAN
        WHEN 'JUNI' THEN 6  -- typo real, DBC
      END,
      -- Texto sin mes pero con rango de días: se infiere del mes del documento.
      IF(dia_ini IS NOT NULL AND dia_fin IS NOT NULL, mes_budat, NULL)
    ) AS mes_efectivo
  FROM doc
),
doc_ventana AS (
  SELECT *,
    SAFE.DATE(IF(mes_efectivo = 12 AND anio_pago > 2025, anio_pago - 1, anio_pago), mes_efectivo, dia_ini) AS desde_texto,
    SAFE.DATE(IF(mes_efectivo = 12 AND anio_pago > 2025, anio_pago - 1, anio_pago), mes_efectivo, dia_fin) AS hasta_texto
  FROM doc_mes
),
-- RESPALDO DE VENTANA (2026-11-12, decidido con Silvana): los documentos cuyo texto no trae periodo ("COMISION
-- HUEVO", "COMISION VUALA", "SEMANA ENERO - FEBRERO", diagonales) salían con `ventana_valida = FALSE` y la persona
-- tenía que fijar inicio y fin a mano. Ahora salen con una ventana propuesta, con la MISMA lógica que
-- `DBC_gold_conciliacion_pago_semanal` (ver ahí el porqué, las excepciones de Leche ene-feb y OROL, y los límites):
-- el viernes anterior al BUDAT del documento con el calendario de cortes, y la orden de compra para la división y
-- para los pagos de varias semanas. Solo se rellena cuando el texto NO da ventana y la división se conoce. Lo que
-- la persona ajuste en pantalla sigue ganando (se guarda contra `doc_id`). Esta tabla NO marca cuáles se infirieron.
sin_periodo_cal AS (
  SELECT
    doc_id, sociedad, division_code AS division, belnr, gjahr,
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
      FROM (SELECT *, fecha_doc AS b, UPPER(texto) AS sgtxt_up, SPLIT(doc_id, '|')[OFFSET(2)] AS belnr, SPLIT(doc_id, '|')[OFFSET(1)] AS gjahr FROM doc_ventana)
    )
  )
  WHERE division_code IS NOT NULL
    AND (desde_texto IS NULL OR hasta_texto IS NULL)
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
    c.doc_id, c.sociedad,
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
)
-- El orden de columnas es el contrato con el gemelo de Airflow (INSERT posicional).
SELECT
  d.sociedad,
  d.doc_id,
  d.comisionista_id,
  COALESCE(s.division, d.division_code) AS division_code,
  COALESCE(s.desde, d.desde_texto) AS desde_texto,
  COALESCE(s.hasta, d.hasta_texto) AS hasta_texto,
  (COALESCE(s.division, d.division_code) IS NOT NULL AND COALESCE(s.desde, d.desde_texto) IS NOT NULL
   AND COALESCE(s.hasta, d.hasta_texto) IS NOT NULL
   AND COALESCE(s.desde, d.desde_texto) <= COALESCE(s.hasta, d.hasta_texto)) AS ventana_valida,
  d.pagado,
  d.pagado_estimado,
  d.fecha_doc,
  d.fecha_pago,
  d.augbl,
  d.texto
FROM doc_ventana d
LEFT JOIN sin_periodo s ON s.doc_id = d.doc_id;
