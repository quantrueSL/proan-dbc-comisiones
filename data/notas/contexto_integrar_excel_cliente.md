# Contexto para integrar el Excel de tarifas faltantes

Resumen de lo que hay que saber del proyecto para esta tarea (viene de las decisiones tomadas con Silvana y el
cliente; el detalle largo está en `data/notas/` y `Queries Final/README.md`).

## Qué pedimos y por qué
- La plantilla (`data/correos/plantilla_tarifas_faltantes_2026-10-28*.xlsx`) lista lo que hoy sale **sin tarifa o sin
  CEDIS** y por tanto sin comisión: materiales sin SET en Botana (p. ej. 20054, 20094, 20191), almacén-oficina sin
  CEDIS (BO47 oficinas 0240/0242, BO48 oficina 0280), llaves sin tarifa (p. ej. 0227 mayoreo), etc.
  Análisis: `data/notas/analisis_arrastres_pagos_2026-10-28.md`.
- La fuente oficial de SET y tarifa es SAP (TX GS01-GS03). Lo ideal es que el cliente lo corrija allí y el senior
  recargue `sap_setleaf_comisiones` y `proan_ZTSD_OV_COM_*`. El Excel es la vía provisional.

## Cómo se calcula (solo lo necesario)
- Tarifa = planta + almacén + oficina de ventas + SET del material + tipo de venta (Huevo añade sociedad).
  SET: `D00_SANDBOX.sap_setleaf_comisiones`. Tarifas: fotos `D00_SANDBOX.proan_ZTSD_OV_COM_{H,BO,IA,L,A}_20260829`.
- CEDIS (almacén+oficina, con 4 escalones) decide **quién cobra**, no la tarifa. Comisionista: `dm_DBC_comisionista`
  (llave sociedad + división + oficina), nunca la tabla de tarifas. Todo agrupa por `comisionista_id` (LIFNR).
- Silver: `Queries Final/.../D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql`; exclusiones en `motivo_exclusion`.

## Decisiones ya tomadas que no se reabren
- No comisionan: oficina 0130 y oficinas de México (Mexico 1, Mexico 2, Carlos). Comisionistas de baja
  (Jonathan 19603 e Irapuato 2; Luis 20254 y Morelia) excluidos.
- Almacenes centrales BO28, BO01, H723, H793: sin CEDIS y sin comisión (cliente, 25-ago).
- Botana: 4 SKUs (17126, 17401, 17402, 17630) sin comisión con fecha de cobro anterior al 22-ago.
- Facturado solo categoría M; cobrado M+P+S.

## Cómo quiere Silvana trabajar
- Respuestas cortas, sin historia larga; comentarios SQL de una línea.
- Una vez aprobado un plan, ejecutar de corrido; pausar solo en decisiones de producto.
- Al meter una llave o campo nuevo, revisarlo en TODAS las capas (silver, gold, engines, filtros, modal, export).
- BigQuery solo SELECT; nunca DDL ni escritura sin autorización explícita en el momento.
- Plantillas para el cliente: simples, mostrar lo ya sabido, amarillo = completar, gris = no hace falta.
- Regla de los gemelos: cambio en `Queries Final/Historico` = cambio en `Airflow` en el mismo commit.
