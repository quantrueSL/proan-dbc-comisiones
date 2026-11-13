# Diferencia pagado − calculado, enero a octubre 2026

Análisis del 10 al 12 de noviembre de 2026. Todo con consultas de solo lectura a BigQuery; no se modificó ningún SQL ni tabla.
Dashboard con el detalle por nivel: https://claude.ai/artifact/FpUHhzHih3b24UG1NYMY2B ("Pagado vs calculado 2026").

## Estándar de cifras

- **Pagado:** `D60_REPORTING.DBC_gold_conciliacion_pago_semanal.pago_real` (BSAK sin impuestos, sin facturas de comisión canceladas). Enero a octubre: 153,561,158.
- **Calculado:** `D60_REPORTING.DBC_gold_conciliacion_producto_diario.comision_total`, por fecha de cobro, con administradores. Enero a octubre: 155,194,522.
- **Ajuste pendiente:** 4 SKUs de Botana (17126, 17401, 17402, 17630) no comisionan con cobro anterior al 22-ago; las tablas aún los traen: 922,107. Calculado ajustado: 154,272,415.
- **Mes:** el del fin del periodo de pago, igual en los dos lados.
- **Diferencia de hoy:** −711,257.

## Puente a la diferencia que queda

| Paso | Monto |
|---|---|
| Diferencia de hoy | −711,257 |
| + Pagos que existen en BSAK y no se ubican en un periodo | +1,144,000 |
| − Primer periodo de enero (cobros de fines de diciembre) | −1,202,946 |
| + Último periodo de octubre, aún sin pagar al corte | +921,441 |
| = Diferencia que queda | +151,238 |

Los dos ajustes de calendario son aproximados (primer periodo de enero y último de octubre de cada división).

## Pagos que existen en BSAK y no se ubican (por qué el lector los descarta)

El periodo sale de un regex sobre el texto (`N-M MES` en DBC, `N AL M DE MES` en PAN). Estos pagos no lo cumplen:

| División | Pagos | Monto | Texto |
|---|---|---|---|
| Huevo PAN | 3 | 397,883 | «COMISION POR COLOCACION…», «COMISIONES PRESTACION DE SERVICIOS POR COLOCACION» (Edgardo Trujillo 14-20 feb, Elías Barba 9-15 may, Rigoberto Guerrero 18-24 jul) |
| Leche | 28 | 248,495 | «COMISION LECHE SEMANA ENERO - FEBRERO», pagados en marzo |
| Botana | 7 | 244,751 | «COMISION VUALA» sin periodo (6) o con diagonales «06/12 AL 20/02/26» (OROL) |
| Huevo + Abarrotes DBC | 6 | 235,192 | «COMISION HUEVO» sin periodo (1-abr y 15-may); 2 de ellos son Croqueta según la PO |
| Leche | 6 | 14,936 | «COMISION LECHE» sin periodo (mayo) y «COMISION DE LECHE» (marzo) |
| Alimento | 1 | 2,742 | «COMISION CROQUETA» sin periodo (15-may) |

Textos exactos, documentos y compensaciones de PAN: ver memoria `huevo_pan_texto_distinto_y_cierre` (Edgardo y Rigoberto: factura original cancelada y reemitida con otro texto).

## Fallback propuesto para el lector de pagos (no aplicado)

Decisión en principio de Silvana (2026-11-12): dejarlo como fallback cuando el texto no traiga periodo.

1. **Periodo:** fin = viernes anterior al `BUDAT` del pago RE, ajustado al calendario de cortes de `dm_DBC_periodo_pago` (periodos que cruzan mes). Validado sobre 5,452 pagos con periodo en el texto: acierta 95.4% DBC y 97.6% PAN.
2. **Verificación (DBC):** secuencia de posiciones de la orden de compra. Cadena de llaves: BSAK (`BUKRS`, `BELNR`, `GJAHR`) → `bkpf_account_document_header.AWKEY` (documento MIRO + año) → `sap_ekbe` (`VGABE='2'`) → `sap_purchasing_orders` (`EBELN`, `EBELP`). Una PO por comisionista+división+año; posiciones en orden de pago.
3. **División:** del texto, o de la PO (`EBELN`) si el texto no la trae.
4. **Excepción puntual:** «ENERO - FEBRERO» (Leche) → 01-ene a 28-feb.
5. **Pendiente al senior:** cargar la cabecera de hojas de entrada de servicios (`ESSR`, y `ESLH`/`ESLL`) para tener un periodo de prestación sin inferir (a confirmar).

Efecto medido (aplicado solo a los 51 pagos identificados): diferencia del año −711K → +433K; suma de |dif| división-mes −14%; Leche 332K → 71K.

## Otras decisiones y hallazgos

- **Cierre de mes:** el cliente no lo va a solucionar; se trata como desfase aceptado.
- **Diciembre:** el calculado solo toma facturas y cobros desde el 2026-01-01 (`DBC_comisiones_calculadas_cobro.sql`, ~líneas 533 y 877). Simulación: facturas desde diciembre suman solo +$241K; lo que pesa son los cobros de fines de diciembre. Con piso de cobro 13-dic, enero (sin Leche) pasa de +16.2% a −2.6%. Detalle en memoria `enero_cuadrar_con_diciembre`.
- **Abiertos sin causa o por confirmar:** Edgardo Trujillo (PAN) 17-23 oct sin pago (−$311K); Alimento Croqueta 6-12 jun (−$97K) y 20-30 jun (−$28K); MIXI 9 KG (110000026820) calculado sin pago (−$39K); Leche mayo (−$35K) y marzo (−$16K); Botana +$411K (enero-febrero por facturas de diciembre y OROL).
- **Agustín y Genaro (Celaya):** no se compensan entre sí salvo septiembre (error operativo ya confirmado).

## Para confirmar con el cliente

Los 11 puntos (con monto, dato y pregunta) están en el nivel 7 del dashboard: MIXI 9 KG; Croqueta 6-12 de junio; Edgardo Trujillo 17-23 de octubre; Leche «ENERO - FEBRERO»; lote del 15 de mayo; pagos del 1 de abril de Agustín Jaimes; Vuala de Ana Karina y Martha Martínez; OROL; facturas canceladas y reemitidas (Edgardo, Rigoberto, Elías); primer pago de enero; texto estándar de los pagos.

## Cambios aplicados en archivos (2026-11-12, sin correr en BigQuery)

- **D50** (`Historico` y `Airflow`): pisos fijos `billing_date >= 2025-11-01` y `AUGDT_clearing_dt >= 2025-12-13` (el calculado trae el arrastre de diciembre; no se rueda cada año).
- **pago_semanal** (`Historico`, `Airflow`, `Datos/sql/v1_`): CTE `sin_periodo` con respaldo de fecha (viernes anterior al `BUDAT` + calendario de cortes), excepción de Leche enero-febrero (rango completo) y de las diagonales de OROL; la guarda de comisionistas es el JOIN final con `oficina_lifnr`; `periodo_fin` ya no usa `ANY_VALUE`.
- **Medido en solo lectura:** pagado enero-octubre 153,561,158 → 154,640,694.
- **Pendiente:** división por orden de compra (Croqueta), secuencia de posiciones para pagos de varias semanas, primer periodo del año desde el corte, correr D50 y las gold, y la pestaña de cortes (usa su propia tabla de pagos).

## Orden de compra en `pago_semanal` (2026-11-12, sin correr en BigQuery)

Para los pagos sin periodo en el texto: división y rango desde la posición de la orden de compra (BSAK → `bkpf` AWKEY → `sap_ekbe` → `sap_purchasing_orders`). El rango va del inicio del rótulo de la posición al día anterior al siguiente periodo legible de las otras posiciones; si no es válido, calendario. Resuelve Huevo de Agustín del 15 de mayo (01 al 22) y mueve $8,561 de Croqueta a Alimento. Pagado enero-octubre con todo el SQL: 154,728,160. Hallazgo aparte: la tabla no es determinista (PAN agosto ±$1,525) por empates en la deduplicación del BSAK.

## Aclaración sobre diciembre (2026-11-13)

El exceso del primer periodo de enero es el cierre de mes (último día de diciembre pagado en enero), que el cliente no va a solucionar. Los pisos de D50 no lo cierran en la tabla de enero a octubre; sirven para que la pestaña de cortes calcule el bloque que se arrastra a enero. La prueba con el paso «+ diciembre» sobrestimó el efecto; vale el resultado con el respaldo de fecha.
