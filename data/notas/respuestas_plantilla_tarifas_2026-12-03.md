# Plantilla de tarifas faltantes: respuestas de Mari y Diego (3-dic-2026)

Resumen del proceso: qué se pidió, qué contestó cada uno, qué cierra, qué se aplicó y qué falta.
Cifras: cobros desde el 1-ene-2026 hasta el 2-dic, tabla `D50_AGGREGATE.DBC_comisiones_calculadas_cobro`.

## 1. Punto de partida

- La plantilla `plantilla_tarifas_faltantes_2026-10-28.xlsx` (Botana) se mandó al cliente para completar tarifas y SET que faltaban. Después se amplió a Huevo, Croqueta, Leche y Abarrotes.
- Los huecos abiertos sumaban **$20.8M cobrados** ($7.7M PAN, $13.1M DBC), en tres tipos:
  - **Material sin SET:** el material no está en ningún SET de tarifa.
  - **Almacén-oficina sin CEDIS:** la llave no tiene fila en la tarifa de SAP.
  - **Sin tarifa para esa llave:** la llave existe, pero no tiene valor para ese SET.
- Las tablas de tarifas de SAP no cambiaron con las actualizaciones del senior: el snapshot `ZTSD_OV_COM_BO_20261104` es idéntico fila por fila al del 29-ago, y `sap_setleaf_comisiones` no se ha movido desde el 1-sep.

## 2. Lo que contestó Mari (`reportes_proan/plantilla_tarifas_faltantes_2026-10-28_maribel.xlsx`)

Llenó identificación, no tarifas. No se puede separar con certeza lo que prellenamos nosotros de lo que escribió ella (la versión v5 enviada no está en el repo); se clasificó por lógica.

| Qué dio | Detalle | Cierra |
|---|---|---|
| Nombres de CEDIS | Casi todas las "Almacén-oficina sin CEDIS". Nuevos: TIJUANA, MONTERREY, MONTERREY 2, VERACRUZ, PUEBLA 2, VALLARTA, MEXICO 2. Confirma los demás (SAN LUIS, SAN CRISTOBAL, TUXTLA 2, AGUASCALIENTES, IRAPUATO). | **No cierra monto**: el nombre no crea tarifa. Unos $10.3M siguen sin tarifa. |
| Comisionista por oficina | RAÚL SALDAÑA FRANCO en H724/0268 ($1.17M, croqueta); JUAN JOSE LOPEZ PRIETO en H708/0009 ($19.9K). | Información nueva en la dimensión; sin efecto en monto. |
| "No paga" Croqueta | 8 materiales MAKA y Fémur de Cerdo, oficina 0039 Iztapalapa. | **$12.1K** como "no comisiona" (pendiente de aplicar). |
| Abarrotes | H702/0005 (mat 18264) y H711/0011 (mat 21153): sí pagan, SET SJABARROTES. Sin tarifa. | No cierra: siguen **$31.3K** sin tarifa. |
| Sin responder | Materiales sin SET de Botana, Huevo y Leche (~$6.7M); Leche H780/0133 y H789/0275, 0277, 0278 ($1.77M); tarifas de "sin tarifa para esa llave"; oficina 0153 de Leche. | Nada. |

## 3. Lo que contestó Diego (último comentario)

> "Ni Tijuana ni Monterrey comisionan ningún producto. Las demás presentaciones tienen la misma comisión respectiva a su producto semejante: switch igual que el demás switch, big igual que el demás big."

**Tijuana y Monterrey no comisionan** (oficinas 0240, 0241, 0242, 0280, 0281): cierra **≈$2.42M** cobrados (Botana $1.88M, Croqueta $0.46M, Leche $0.08M) más unos $37K de materiales sin SET en esas oficinas. La 0281 apareció después de la plantilla.

**Presentaciones nuevas con la tarifa del producto semejante.** Se probó contra el pago semanal de Botana (semanas de mitad de mes, 97 comisionista-semana):

| Material | Familia propuesta | Resultado contra lo pagado |
|---|---|---|
| 20054 BIG ABUELITA | BIG | Confirmado |
| 20090 BIG DUO FRCRM | BIG | Confirmado |
| 20191 SW CAKE CREM C/14 | SWICH | Confirmado desde octubre |
| 20094 SW CAKE 10 PACK | SWICH | **No se paga**: al incluirlo empeora. Es el mismo producto que 17401, uno de los 4 SKUs sin comisión. |
| 20100 SW CAKE CREM C/9 | SWICH | Empeora al incluirlo; pocos datos (vende desde el 28-oct). |
| 20144 SORPRESA BNA | no es switch ni big | Sin datos suficientes (vende desde el 20-nov). |

- Con BIG para 20054 y 20090 y SWICH para 20191, cuadran **84 de 97** comisionista-semana (±$1), contra 2 sin ellos. El error absoluto baja de $92K a $17K. Por azar sería 1–3%.
- Las semanas de cierre de mes no sirven para juzgar: el corte de mes tapa todo.
- La regla de Diego ("switch = switch") contradice los pagos reales en 20094 y 20100.

## 4. Qué se aplicó

Cambios en `Queries Final/{Airflow,Historico}/D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql`:
1. Las 5 oficinas de Tijuana y Monterrey se marcan EXCLUIDA con motivo "Tijuana/Monterrey no comisionan".
2. Los materiales 20054 y 20090 entran al SET BIG_CHO y el 20191 al SET SWICH, solo si siguen sin SET en el maestro.
3. 20094, 20100 y 20144 **no** se asignan.

Prueba en seco contra la tabla actual: ver sección 5.

## 5. Resultado de la prueba en seco

Se corrió la consulta completa de la silver (12 meses, 5.77M líneas, solo lectura) y se comparó línea por línea con la tabla actual. Mismas líneas en ambos lados, ninguna perdida ni nueva. Cambian 35,536 líneas:

| Cambio | Líneas | Cobrado | Comisión cobrada |
|---|---|---|---|
| Tijuana/Monterrey → EXCLUIDA (antes SIN_CEDIS $2.42M, SIN_SET $37K, ya excluidas por los 4 SKUs $27K) | 11,671 | $2.48M | 0 |
| 20054 BIG ABUELITA: SIN_SET → OK | 11,726 | $1.16M | $108.3K |
| 20090 BIG DUO FRCRM: SIN_SET → OK | 4,300 | $0.39M | $37.6K |
| 20191 SW CAKE CREM C/14: SIN_SET → OK | 6,551 | $0.52M | $50.8K |
| Los 3 materiales: SIN_SET → SIN_TARIFA (la llave no tiene fila de tarifa) | 12 | $4.8K | 0 |

- Comisión devengada de los 3 materiales: $200.7K; cobrada: $196.8K.
- El resto de la tabla no cambia en `comision_mxn` (diferencia 0). En `comision_cobrada` hay $1.6K de diferencia, que atribuyo a cobros nuevos de BSAD desde la última carga; no lo verifiqué.
- Hallazgo durante la prueba: un `NOT IN` contra una lista con un valor nulo descartaba los 3 materiales sin avisar. Ya está corregido en ambos archivos.
- Los dos archivos SQL están editados pero **no se han cargado a BigQuery**; la tabla real sigue igual.

## 6. Qué falta

- **Recarga:** el senior tiene que recargar D50 y luego D60 para que las pantallas vean los cambios. Hasta entonces la app sigue con la silver anterior.
- **Preguntar al cliente:** si 20094 y 20100 de verdad comisionan (los pagos dicen que no) y a qué SET corresponde 20144 SORPRESA BNA.
- **Croqueta 0039:** aplicar el "No paga" de los 8 materiales de Iztapalapa ($12.1K) y MEXICO 2 (0152, $247).
- **Tarifas que nadie ha dado:**
  - Abarrotes 0005 y 0011 (tarifa por material).
  - 0227 Celaya Genaro ($826K) y las demás llaves de Botana sin tarifa (~$80K).
  - Llaves de Croqueta y Leche sin tarifa.
  - Leche H780/0133 y H789/0275, 0277, 0278 ($1.77M).
  - Huevo: 10 materiales sin SET ($2.9M, casi todo PAN) y las oficinas sin tarifa de HPORTALES (PAN H707/0106, DBC H721/0149).
- **Oficina 0153 de Leche (Aguascalientes, Vallarta):** el cliente dijo que comisiona solo en algunos CEDIS; falta saber cuáles.
- **Dimensión de comisionistas:** dar de alta RAÚL SALDAÑA FRANCO en 0268 y JUAN JOSE LOPEZ PRIETO en 0009 si se confirma.
