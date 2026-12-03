-- =============================================================================
-- Reinsertar sap_VBAK / sap_VBAP (sep-nov 2026) desde los snapshots diarios de D10
-- =============================================================================
-- Causa: el filtro de extracción cambió el 22/09 (b58c014) y el borrado de D30
-- (3 días, 56bc592) dejó de ser coherente; D30 perdió pedidos. Los snapshots
-- D10_POSTPROCESSING.sap_VBAK_YYYYMMDD / sap_VBAP_YYYYMMDD sí los tienen.
--
-- Medido (solo lectura) el 2026-12-01, pedidos con ERDAT >= 2026-09-01:
--   VBAK: 220.921 pedidos están en snapshots y no en D30.
--   VBAP: 5.588.520 líneas están en snapshots y no en D30.
-- Hallazgo aparte: sap_VBAP de D30 trae ~470 mil líneas DUPLICADAS en septiembre
-- (filas idénticas, ~25% del mes) y unas miles en oct/nov. Por eso este script
-- NO solo inserta: reconstruye el tramo >= 2026-09-01 y deja UNA fila por llave.
--
-- Regla por llave (MANDT,VBELN[,POSNR]): gana la fila que ya está en D30; si no
-- está, la del snapshot más reciente. Así no se pisa nada de lo vigente.
--
-- ORDEN: (0) respaldo, (1) VBAK, (2) VBAP, (3) verificación. Cada bloque va en
-- transacción: si algo falla, no queda a medias.
-- Antes de correr: corregir el filtro de borrado en etl/D30_INTEGRATION/
-- sap_vbak.sql y sap_vbap.sql, o la siguiente carga lo vuelve a perder.
-- =============================================================================

-- (0) RESPALDO (clon sin copia física, casi gratis). Cámbiales el nombre si quieres.
CREATE TABLE `proan-quantrue.D30_INTEGRATION.sap_VBAK_bak_20261201`
  CLONE `proan-quantrue.D30_INTEGRATION.sap_VBAK`;
CREATE TABLE `proan-quantrue.D30_INTEGRATION.sap_VBAP_bak_20261201`
  CLONE `proan-quantrue.D30_INTEGRATION.sap_VBAP`;


-- (1) VBAK ---------------------------------------------------------------
BEGIN TRANSACTION;

CREATE TEMP TABLE vbak_nuevo AS
SELECT * EXCEPT (prio, suf, rn)
FROM (
  SELECT u.*,
         ROW_NUMBER() OVER (PARTITION BY MANDT, VBELN ORDER BY prio, suf DESC) AS rn
  FROM (
    SELECT t.*, 0 AS prio, '' AS suf
    FROM `proan-quantrue.D30_INTEGRATION.sap_VBAK` t
    WHERE ERDAT >= '2026-09-01'
    UNION ALL
    SELECT s.*, 1 AS prio, _TABLE_SUFFIX AS suf
    FROM `proan-quantrue.D10_POSTPROCESSING.sap_VBAK_2026*` s
    WHERE _TABLE_SUFFIX >= '0901' AND s.ERDAT >= '2026-09-01'
  ) u
)
WHERE rn = 1;

DELETE FROM `proan-quantrue.D30_INTEGRATION.sap_VBAK` WHERE ERDAT >= '2026-09-01';
INSERT INTO `proan-quantrue.D30_INTEGRATION.sap_VBAK` SELECT * FROM vbak_nuevo;

COMMIT TRANSACTION;


-- (2) VBAP ---------------------------------------------------------------
BEGIN TRANSACTION;

CREATE TEMP TABLE vbap_nuevo AS
SELECT * EXCEPT (prio, suf, rn)
FROM (
  SELECT u.*,
         ROW_NUMBER() OVER (PARTITION BY MANDT, VBELN, POSNR ORDER BY prio, suf DESC) AS rn
  FROM (
    SELECT t.*, 0 AS prio, '' AS suf
    FROM `proan-quantrue.D30_INTEGRATION.sap_VBAP` t
    WHERE ERDAT >= '2026-09-01'
    UNION ALL
    SELECT s.*, 1 AS prio, _TABLE_SUFFIX AS suf
    FROM `proan-quantrue.D10_POSTPROCESSING.sap_VBAP_2026*` s
    WHERE _TABLE_SUFFIX >= '0901' AND s.ERDAT >= '2026-09-01'
  ) u
)
WHERE rn = 1;

DELETE FROM `proan-quantrue.D30_INTEGRATION.sap_VBAP` WHERE ERDAT >= '2026-09-01';
INSERT INTO `proan-quantrue.D30_INTEGRATION.sap_VBAP` SELECT * FROM vbap_nuevo;

COMMIT TRANSACTION;


-- (3) VERIFICACIÓN (deben dar ~3.000 pedidos/día de lunes a sábado y 0 duplicados)
SELECT FORMAT_DATE('%Y-%m', ERDAT) AS mes, COUNT(DISTINCT VBELN) AS pedidos,
       COUNT(DISTINCT ERDAT) AS dias
FROM `proan-quantrue.D30_INTEGRATION.sap_VBAK`
WHERE ERDAT >= '2026-08-01' GROUP BY mes ORDER BY mes;

SELECT FORMAT_DATE('%Y-%m', ERDAT) AS mes, COUNT(*) AS lineas,
       COUNT(*) - COUNT(DISTINCT CONCAT(MANDT, VBELN, POSNR)) AS duplicadas
FROM `proan-quantrue.D30_INTEGRATION.sap_VBAP`
WHERE ERDAT >= '2026-08-01' GROUP BY mes ORDER BY mes;

-- Si hay que deshacer: CREATE OR REPLACE TABLE sap_VBAK CLONE sap_VBAK_bak_20261201
-- (ídem VBAP). Ojo: el clon conserva el esquema y la partición por ERDAT (mes).
