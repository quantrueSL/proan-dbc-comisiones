# Cargar a BigQuery los cambios de Tijuana/Monterrey y los 3 materiales de Botana

Cambios ya editados (no cargados) en `Queries Final/{Airflow,Historico}/D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql`.
Detalle del porqué y de la prueba en seco: [respuestas_plantilla_tarifas_2026-12-03.md](respuestas_plantilla_tarifas_2026-12-03.md).

**Correr los de `Historico/`** (corrección: antes te dije Airflow). Son `CREATE OR REPLACE TABLE`: reconstruyen la tabla completa y la reemplazan de una vez, sin el hueco del DELETE+INSERT, y además rehacen las facturas desde nov-2025 que el Airflow (ventana de 12 meses desde el 1-dic-2025) no tocaría. El Airflow daría el mismo resultado hoy, pero es para el refresco diario.

Tiempo: D50 ≈ 3–5 min (la misma consulta en solo lectura tardó ~3 min). Los D60 **no están cronometrados**.
Requiere una cuenta con permiso de escritura en D50 y D60 (la cuenta `salvarezqt` no pudo ni crear jobs en `proan-quantrue` en la prueba de lectura; hay que verificarlo).

## Orden

Todo desde la carpeta `Queries Final/Historico`, en la región `us-west4`.

| Paso | Archivo | Se puede en paralelo con |
|---|---|---|
| 1 | `D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql` | — (primero y solo) |
| 2a | `D60_REPORTING/DBC_gold_comision_diaria_v2.sql` | 2b, 2c |
| 2b | `D60_REPORTING/DBC_gold_conciliacion_pago_semanal.sql` | 2a, 2c |
| 2c | `D60_REPORTING/DBC_gold_conciliacion_factura_linea.sql` | 2a, 2b |
| 3 | `D60_REPORTING/DBC_gold_conciliacion_producto_diario.sql` | — (después de 2c, sale de esa gold) |

- Solo 2a y 2b leen D50 y alimentan lo que se ve en la pantalla de Botana (comisión diaria y pago semanal). Si hay prisa: pasos 1, 2a y 2b.
- `DBC_gold_conciliacion_pago_documento` y `_pago_linea` no leen D50, no hace falta correrlas.
- El gemelo de `Airflow/` ya lleva el mismo cambio (regla de los gemelos); no se corre ahora, queda listo para el refresco diario.

## Comandos

```bash
cd "c:/Dev/proan-dbc-comisiones/Queries Final/Historico"

# 1. Silver (primero)
bq query --use_legacy_sql=false --location=us-west4 --project_id=proan-quantrue < "D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql"

# 2. Gold (en paralelo; tres terminales o con &)
bq query --use_legacy_sql=false --location=us-west4 --project_id=proan-quantrue < "D60_REPORTING/DBC_gold_comision_diaria_v2.sql" &
bq query --use_legacy_sql=false --location=us-west4 --project_id=proan-quantrue < "D60_REPORTING/DBC_gold_conciliacion_pago_semanal.sql" &
bq query --use_legacy_sql=false --location=us-west4 --project_id=proan-quantrue < "D60_REPORTING/DBC_gold_conciliacion_factura_linea.sql" &
wait

# 3. Después de factura_linea
bq query --use_legacy_sql=false --location=us-west4 --project_id=proan-quantrue < "D60_REPORTING/DBC_gold_conciliacion_producto_diario.sql"
```

## Riesgos

- `CREATE OR REPLACE` es atómico: si falla, la tabla anterior queda intacta. Solo falla con "partitioning spec" si la tabla existente tuviera otro particionado (no cambié el particionado, así que no debería).
- Antes del paso 1, si quieres poder volver atrás: `bq cp proan-quantrue:D50_AGGREGATE.DBC_comisiones_calculadas_cobro proan-quantrue:D50_AGGREGATE.DBC_comisiones_calculadas_cobro_respaldo_20261203` (es una escritura, la haces tú; bórrala después).
- Si un paso falla con `Inserted row has wrong column count`, la tabla tiene un esquema viejo; aquí no cambié columnas, así que no debería pasar.

## Verificación al terminar (solo lectura)

```sql
-- Debe dar: Tijuana/Monterrey en EXCLUIDA y los 3 materiales en OK
SELECT status, motivo_exclusion, COUNT(*) lineas, ROUND(SUM(monto_cobrado)) cobrado
FROM `proan-quantrue.D50_AGGREGATE.DBC_comisiones_calculadas_cobro`
WHERE division = 'BO' AND se_cobro AND fecha_cobro >= '2026-01-01'
  AND (oficina_ventas IN ('0240','0241','0242','0280','0281') OR matnr IN ('20054','20090','20191'))
GROUP BY 1, 2 ORDER BY 1, 2;
```

Esperado (de la prueba en seco, tomando solo cobros desde el 1-ene): los 3 materiales con status OK y unos $2.07M cobrados (20054 $1.16M, 20090 $0.39M, 20191 $0.52M); las oficinas de Tijuana/Monterrey con status EXCLUIDA y motivo "Tijuana/Monterrey no comisionan" (en Botana ≈ $1.9M).

---

## Para quien continúe (Silvana no estará varios días)

**¿Hay que cambiar algo en `Airflow/`?** El código no: el gemelo `Airflow/D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql` ya lleva los mismos tres cambios que el de `Historico/` (se comparó el cuerpo de ambos: solo difieren en la lógica de ventana, a propósito). No cambió ninguna columna, así que el `INSERT` posicional sigue válido.

Lo que sí hay que hacer, en este orden:

1. **URGENTE: subir al DAG este archivo (copia manual, el DAG no lo lee del repo):**
   `Queries Final/Airflow/D50_AGGREGATE/DBC_comisiones_calculadas_cobro.sql`
   Es el único archivo de Airflow que cambió. Hacerlo **antes de la próxima corrida diaria (~14:50 UTC)**: si el DAG corre con su copia anterior, su `DELETE` + `INSERT` de los últimos 12 meses deshace la carga (Tijuana/Monterrey vuelven a SIN_CEDIS y los 3 materiales a SIN_SET). Dónde vive la copia del DAG no está en este repo; en octubre se copió a mano (ver nota `airflow_dag_sql_desactualizado`) y quien mantiene el DAG sabe dónde. Después de subirlo, comprobar tras la siguiente corrida que la consulta de verificación sigue dando el mismo resultado.
2. **Comprobar que los pasos 1–3 de arriba se corrieron completos.** Silvana corrió "el SQL"; confirmar con la consulta de verificación que la silver ya tiene Tijuana/Monterrey en EXCLUIDA y los 3 materiales en OK, y que los gold (comisión diaria, pago semanal, factura línea, producto diario) se corrieron después.
3. **Commit** de los dos archivos de D50 (Airflow e Historico, juntos por la regla de los gemelos) y de estas notas. _(Ya hecho el 3-dic; ver `git log`.)_
4. **Quitar la condición duplicada de la app** (opcional, ya no hace nada): `SKUS_SIN_COMISION` en `apps/comisionesbi/comisionesbi/conciliacion_cortes_service.py` (líneas ~102–107, 616, 706). Quedó anotado en su comentario que se borra cuando la silver recargada ya excluya los 4 SKUs.
5. **Mirar si cambió el pago semanal de Botana** después de la recarga: debería haber menos diferencia pagado−calculado en las semanas de mitad de mes de oct-nov (en la prueba cuadraron 84 de 97 comisionista-semana).

**Pendientes con el cliente** (no dependen de código): si 20094 SW CAKE 10 PACK y 20100 SW CAKE CREM C/9 comisionan (los pagos dicen que no), a qué familia pertenece 20144 SORPRESA BNA, y el resto de la sección 6 de `respuestas_plantilla_tarifas_2026-12-03.md`.
