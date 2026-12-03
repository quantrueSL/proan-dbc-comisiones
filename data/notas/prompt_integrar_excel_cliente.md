# Prompt para integrar el Excel de tarifas faltantes cuando el cliente lo devuelva

Pegar en Claude Code, abierto en la raíz del repo, y añadir la ruta del Excel recibido.

---

Soy colega de Silvana, que está fuera. El cliente devolvió la plantilla de tarifas faltantes
(`data/correos/plantilla_tarifas_faltantes_2026-10-28*.xlsx`, ruta del recibido abajo). Quiero integrar lo que
rellenó a la herramienta de comisiones DBC/PAN.

Antes de nada lee `data/notas/contexto_integrar_excel_cliente.md` (contexto, decisiones ya tomadas y forma de
trabajar) y `data/notas/analisis_arrastres_pagos_2026-10-28.md` (qué pedimos y por qué).

Qué trae la plantilla: por división, (A) materiales sin SET y (B) oficinas/almacenes sin tarifa o sin CEDIS,
con celdas amarillas que el cliente completa (SET, tarifa por SET × tipo de venta, ¿paga comisión?). Léela por
contenido, no por nombres de hoja (ver `scripts/tablas_cliente.py`). Lo vacío o con texto ambiguo NO se asume.

Reglas:
- BigQuery solo lectura (SELECT). Nada de CREATE/INSERT/UPDATE/DELETE ni `tablas_cliente.py --cargar` sin mi OK.
- No toques `sap_setleaf_comisiones`, `proan_ZTSD_OV_COM_*` ni D30 (los carga el senior). Si ya traen lo nuevo, no hace falta nada.
- Regla de gemelos: cambio en `Queries Final/Historico` = cambio en su gemelo de `Airflow` en el mismo commit.
- Sin commit ni envíos al cliente sin que lo pida. Respuestas cortas.

Pasos:
1. Resume qué respondió y qué dejó en blanco; lista dudas o contradicciones y pregúntamelas.
2. Mide con SELECT cuánto cobrado y líneas hoy salen sin tarifa/sin CEDIS por cada caso respondido y cuánta
   comisión se añadiría (`D50_AGGREGATE.DBC_comisiones_calculadas_cobro`).
3. Propón dónde entra cada dato (SET y tarifa como complemento en D20 que la silver una a SAP con prioridad a
   SAP; "no paga" como `motivo_exclusion`; CEDIS en la cascada existente) y espera mi OK.
4. Implementa, hila por todas las capas y recalcula en el orden de `Queries Final/README.md`; comprueba qué
   tabla lee cada pantalla antes de dar algo por reflejado.
5. Verifica antes/después por división y semana con cifras; di qué no pudiste comprobar.
