# 18 · Análisis de carreras

La pestaña **Correr** reúne todas tus carreras y abre cada una con **todo lo que registran el Apple Watch y la Fitbit Air**. El cálculo vive en el módulo `RunKit` del paquete, sin interfaz y con pruebas en Linux. La importación ampliada está en `SyncKit` y en `HealthKitProvider`, y las pantallas en `App/Features/Runs`.

## 0. En resumen

- **Cada carrera, segundo a segundo.** Se reconstruye uniendo las dos fuentes:
  - distancia del GPS del Watch, de sus muestras (en cinta) o de los parciales de la Fitbit;
  - FC del Watch, con la de la Fitbit donde falte;
  - altitud y pendiente, cadencia, potencia y dinámica de carrera.
- **El análisis de cada carrera** incluye:
  - parciales y vueltas;
  - ritmo ajustado por pendiente;
  - zonas de FC, ritmo y potencia;
  - mejores marcas y récords;
  - curvas de ritmo y potencia y subidas;
  - carga (TRIMP y rTSS) y VO₂ máx. estimado;
  - eficiencia, desacoplamiento aeróbico y deriva de FC;
  - técnica con valoración;
  - Apple Watch frente a Fitbit;
  - tiempo y carreras parecidas;
  - series detectadas aunque no marcaras vueltas;
  - tus segmentos, con tu posición en cada uno;
  - RPE, zapatillas y exportación GPX.
- **La pestaña Correr** muestra:
  - tu plan de entrenamiento y la carrera objetivo con su predicción ajustada al desnivel y al calor;
  - volumen por semanas, meses y años, y racha;
  - forma, fatiga y frescura, y el riesgo de lesión;
  - VDOT, predicciones y ritmos de entrenamiento;
  - VO₂ máx. de las tres fuentes;
  - récords, segmentos y tendencias (6 meses, un año o todo);
  - tus zonas y tus zapatillas.
- **Entrenos en el Apple Watch.** Cada sesión del plan (o un entreno suelto) se manda al reloj con WorkoutKit, con sus pasos y avisos de ritmo.
- **Historial completo.** Además de los 6 meses de la primera importación, se traen todas tus carreras antiguas de las dos fuentes (§1).
- **Análisis del entrenador con IA.** Es opcional, se hace con tu clave y nunca recibe coordenadas.
- **Rendimiento.** El análisis de cada carrera se guarda en caché (`run_summary`), así que la pestaña abre al instante. Solo se recalcula si cambia la carrera (por ejemplo, si llega su parte de la Fitbit), tu FC máxima o tu sexo (de ellos sale la carga) o la versión del análisis.

## 1. Datos de cada dispositivo

| Dato | Apple Watch (Salud) | Fitbit Air (Google Health API) |
|---|---|---|
| Ruta GPS con altitud | Sí | No (la pulsera no tiene GPS) |
| Distancia | Ruta o muestras por tramos (cinta) | Parciales por km y total |
| FC | Muestras cada ~5 s | Muestras cada 1–5 s |
| Velocidad y potencia | Series | — |
| Zancada, oscilación vertical, contacto con el suelo | Series | Medias de la carrera y de cada parcial |
| Cadencia | Serie (pasos por tramo) | Media y por parcial |
| Pausas | Manuales y automáticas | Manuales y automáticas |
| Vueltas, segmentos, intervalos | Vueltas, segmentos y actividades del entreno | Vueltas (`splitSummaries`) |
| Tiempo, humedad, estado del cielo | Sí | — |
| Desnivel positivo y negativo | Sí | Positivo |
| Otros | FC de recuperación a 1 min, esfuerzo (1–10), METs | Tiempo en zonas de Fitbit, minutos en zona activa, VO₂ máx. de la carrera |

**Importación:**

- **Watch.** La primera vez que se abre esta versión, los entrenos ya importados se releen una vez para completar estos datos (`apple_detail_version`).
- **Fitbit.** Se descarga la FC segundo a segundo de todas las carreras que aún no la tienen, con un tope de 60 por sincronización.
- **Historial completo.** Después de la primera importación, `SyncEngine.importHistory` sigue hacia atrás hasta el primer dato de cada fuente (doc. 10 §6): los entrenos del Watch con su ruta y series, y los de la Fitbit con sus parciales y su FC. La biblioteca de carreras (`RunLibrary.allRuns`) fusiona también las anteriores a la ventana del motor, así que récords, volumen, tendencias y segmentos cubren toda tu vida de corredor.

## 2. La carrera segundo a segundo (`RunSeriesBuilder`)

1. **Distancia**, por este orden de preferencia:
   1. GPS del Watch: sin puntos imprecisos (> 50 m), sin saltos imposibles (> 12 m/s) y sin lo recorrido en pausa. Se escala a la distancia oficial del entreno si difiere menos de un 15 %.
   2. Muestras de distancia del Watch (cinta o sin GPS).
   3. Velocidad del Watch.
   4. Parciales de la Fitbit.
   5. Ritmo medio.
2. **Velocidad.** La del reloj cuando no hay GPS; si no, la derivada de la distancia en ~15 s de tiempo activo (junto a una pausa no se frena de mentira).
3. **En movimiento.** Sin pausa y sin estar parado más de 10 s seguidos.
4. **FC.** La del Watch si cubre al menos un 30 % de la carrera, completando con la de la Fitbit donde falte; si no, la de la Fitbit.
5. **Altitud** suavizada ~30 s y pendiente sobre ~20 s de recorrido. **Ritmo ajustado (GAP)** con la curva empírica de Strava, a igual frecuencia cardiaca [R79].
6. **Cadencia, potencia y dinámica** interpoladas en huecos cortos. Sin cadencia del reloj, se usa la de cada parcial de la Fitbit.

## 3. Fórmulas (`RunPhysiology`)

| Cálculo | Fórmula | Referencia |
|---|---|---|
| VDOT | VO₂(v) / %VO₂(t), con VO₂(v) = −4,60 + 0,182258·v + 0,000104·v² (v en m/min) y %VO₂(t) = 0,8 + 0,1894393·e^(−0,012778·t) + 0,2989558·e^(−0,1932605·t) | Daniels y Gilbert (1979) |
| Predicciones | Tiempo que da ese VDOT en cada distancia (bisección) | Daniels |
| Ritmos | E 62–70 %, M ritmo de maratón previsto, T 88 %, I 97,5 %, R 105 % del VDOT | *Daniels' Running Formula* |
| Riegel | T₂ = T₁ · (D₂/D₁)^1,06 | Riegel (1981) |
| GAP | velocidad · (1 + 0,0287·g + 0,00152·g²), g = pendiente en %: +4 % cuesta un 14 % más; bajar ayuda como mucho un 14 % (hacia el −9 %) | Strava (Robb, 2017) [R79]. El coste energético de Minetti et al. (2002) [R75], medido en cinta, exagera subidas y bajadas frente a lo que hacen los corredores |
| VO₂ máx. estimado | VO₂(v_GAP) / ((FC/FCmáx − 0,37) / 0,64), solo con 12 min o más en movimiento y FC entre el 65 y el 98 % de la máxima | Swain et al. (1994) |
| TRIMP | Banister segundo a segundo con los coeficientes por sexo del motor (ALG-CAR) | Banister (1991) |
| rTSS e intensidad | IF = GAP medio / velocidad de umbral (T); rTSS = horas · IF² · 100 | Coggan, adaptado a carrera |
| Forma, fatiga y frescura | CTL (media exponencial 42 días) y ATL (7 días) del TRIMP diario de las carreras; TSB = CTL − ATL | Banister, Coggan |
| Eficiencia | GAP (m/min) / FC media | Friel |
| Desacoplamiento | (EF 1.ª mitad − EF 2.ª mitad) / EF 1.ª mitad, con 20 min o más y FC en al menos el 70 % del tiempo | Friel |
| Potencia crítica | 95 % de la mejor media de 20 min (o 90 % de la de 10 min) de los últimos 90 días | — |

**VDOT actual.** Es la mejor marca de 3 km o más de los últimos 120 días. Si la mediana de los VO₂ máx. estimados de tus últimas carreras es más alta, se usa la media de los dos: las marcas de entrenamiento lo infravaloran. La tarjeta dice de dónde sale (la marca, con su fecha, y si se ha promediado con lo estimado).

## 4. Análisis de una carrera

**Cabecera y cifras:**

- Récords de la carrera.
- Distancia, tiempo en movimiento y total, ritmo medio y GAP.
- FC media y máxima, ritmo más rápido y desnivel.
- Cadencia, potencia, zancada y calorías.
- TRIMP, rTSS y VO₂ máx. estimado.
- Recuperación de FC y esfuerzo de Apple.

**Mapa.** Coloreado por ritmo, FC, altitud, potencia o cadencia (quintiles), con marcas de cada km, salida y llegada.

**Gráficas:**

- Ritmo con GAP, FC con las dos fuentes, altitud, cadencia, potencia, zancada, oscilación y contacto.
- Por distancia o por tiempo, con selección al deslizar el dedo.
- La escala no se deja aplastar por un pico suelto (un parón, un salto del GPS): se dibuja entre los percentiles 2 y 98. El ritmo va con lo rápido arriba y marcas cada medio minuto.

**Tramos:**

- **Parciales por km:** ritmo, GAP, FC y desnivel.
- **Vueltas o intervalos:** los del Watch o, si no hay, los de la Fitbit.
- **Series detectadas** (`IntervalDetector`), aunque no marcaras vueltas:
  - la velocidad ajustada por pendiente, suavizada ~16 s, se parte en dos grupos (k-medias) que tienen que diferir al menos un 15 %; si la mitad rápida vuelve a partirse en dos escalones claros (calentamiento suave, series y trote aún más lento), las series son solo el de arriba;
  - con histéresis: una serie empieza al pasar el corte y no acaba hasta bajar a medio camino del ritmo de abajo, así que una bajada o un bache de ritmo no la parten en dos;
  - los tramos de menos de 12 s se funden con los vecinos; una serie es un tramo rápido de 30 s y 100 m o más. Las series cuentan el tiempo activo; la recuperación, también el tiempo parado con el reloj en pausa;
  - hacen falta 3 series, que las recuperaciones vayan al menos un 25 % más lentas que las series (o parado), que lo rápido y lo lento no vayan con el terreno (eso son las cuestas de un rodaje) y que lo rápido sea entre el 10 y el 70 % del tiempo en movimiento (un rodaje con paradas no cuenta);
  - nombre: primero las distancias y tiempos de siempre (400 m, 1 km, 3 min…); si no, «6 × 750 m» si las distancias son parecidas y redondas, «5 × 3 min» si lo son los tiempos, y si no «n cambios de ritmo»;
  - de cada una, distancia, tiempo, ritmo, FC y recuperación; del conjunto, ritmo medio, recuperación media, caída (última frente a primera) y regularidad.
- **Segmentos:** tus tramos por los que pasa esta carrera, con el tiempo y la posición entre todas tus pasadas; desde aquí se crean (§9).
- **Aviso de pico:** si la carrera fue más de un 10 % más larga que la más larga de los 30 días anteriores (§6).

**Zonas:**

- FC: Z1–Z5 del motor.
- Ritmo: recuperación, E, M, T, I, R, con el VDOT.
- Potencia: cinco zonas con la potencia crítica.

**Rendimiento dentro de la carrera:**

- Mejores marcas (400 m a maratón) y curvas de ritmo y de potencia.
- Subidas: de 15 m o más, con al menos un 3 % de pendiente y 150 m de longitud; con su VAM.
- Eficiencia aeróbica, con la interpretación del desacoplamiento: menos de un 5 % es buena base, de 5 a 10 % hay algo de deriva y más de un 10 % es mucha deriva.

**Técnica (valoración orientativa):**

| Métrica | Excelente | Buena | Mejorable | A trabajar |
|---|---|---|---|---|
| Cadencia | — | 170–192 ppm | 162–169 | < 162 |
| Contacto con el suelo | < 240 ms | 240–259 | 260–289 | ≥ 290 |
| Oscilación vertical | < 6,5 cm | 6,5–8,4 | 8,5–10,4 | ≥ 10,5 |
| Ratio vertical | < 6,1 % | 6,1–7,4 | 7,5–8,6 | ≥ 8,7 |

**Apple Watch frente a Fitbit Air:**

- Distancia, FC media, cadencia, calorías y VO₂ máx.
- Diferencia media de FC y límites de concordancia al 95 %, en los segundos que tienen las dos.

**Contexto de la carrera:**

- Tiempo, con aviso si hacía calor.
- Carreras parecidas: salida a menos de 300 m y distancia ±15 %; si no hay, por distancia. Con la diferencia de ritmo y de eficiencia.

**Lo que añades tú:**

- RPE, zapatillas y exportación **GPX**, con FC y cadencia en la extensión de Garmin, para llevarla a otras apps.

## 5. Pestaña Correr

Arriba, **la semana en una esfera**: los km corridos sobre los que tocan (los del plan o, sin él, lo que sueles hacer), con un tramo del bisel por sesión, encendido si está hecha. A los lados, los días que faltan para tu carrera y lo que harías hoy; sin carrera, cuántas llevas esta semana y las semanas seguidas corriendo. Debajo, tres apartados:

**Entreno — lo que toca:**

- Las propuestas del plan (§8), con lo que tocaba y lo que se propone dibujados a la misma escala.
- Tu plan: el próximo entreno con su forma, la semana con cada sesión y su estado (hecha, a medias, sin hacer, hoy, pendiente) y cuánto del plan llevas hecho (§8). «El plan completo» enseña los km de cada semana, por fases.
- Tu carrera objetivo: lo que harías hoy frente a tu objetivo y lo que le añaden el desnivel y el calor (§7). Desde ahí, la estrategia y la tira de ritmos.
- Riesgo de lesión (§6).
- «Tus zonas y ritmos» (pantalla propia): ritmos de entrenamiento con su propósito y zonas de FC, ritmo y potencia. Las de FC se mueven con tu pulso en reposo, y la pantalla dice de dónde sale la FC máxima que usan (tu edad, tus entrenos o la que has puesto); se cambia en Perfil › Tus datos.
- Zapatillas: km por par con barra hasta el límite. Se gestionan en su propia pantalla (añadir, predeterminadas, retirar y borrar).

**Progreso — cómo vas:**

- Volumen de las últimas 12 semanas o meses, o de todos los años, con la racha de semanas corriendo.
- Forma, fatiga y frescura, con consejo y aviso si la forma sube demasiado deprisa (> 6 en una semana).
- Lo que puedes correr hoy, de 5 km a maratón, y tu VDOT.
- VO₂ máx. de 6 meses, un año o todo: el del Watch, el de la Fitbit (el diario o, si no llega, el de cada carrera) y el estimado por la app. Los valores de cada carrera se ven como puntos, con una línea que es su media móvil de cinco carreras, y arriba el último valor de cada fuente.
- Tendencias de 6 meses, un año o todo: ritmo, eficiencia, VO₂ máx., FC, cadencia, zancada, contacto, oscilación, potencia y desacoplamiento, con la mejora o el empeoramiento. Cada carrera es un punto y la línea es la media móvil de cinco.

**Carreras — lo que has corrido:**

- Las últimas seis y «Todas tus carreras»: por meses, con filtro por año y por distancia; se carga al desplazarte, aunque sean años de historial.
- Récords (1 km, milla, 3, 5 y 10 km, media y maratón), tirada más larga y carrera con más desnivel; cada fila abre su carrera.
- Segmentos: tus tramos con tu mejor tiempo y cuántas pasadas llevas (§9).

## 6. Riesgo de lesión (`InjuryRisk`)

**Cociente de carga aguda y crónica (ACWR):**

- Con la **carga de todo el día** que calcula el motor (TRIMP del día entero: carreras, fuerza, bici, caminar…), no solo la de las carreras.
- Medias exponenciales de 7 y 28 días (λ = 2 / (N + 1); Williams et al., 2017 [R13]); hacen falta 28 días con datos y cuatro de los siete últimos.
- **Llega hasta ayer.** El día de hoy está a medias: si contara, cada mañana parecería que has descansado y el cociente bajaría casi un 20 % solo por haber dormido. Lo de hoy entra en cuanto ya lo sube por encima del de ayer (tras un entreno fuerte se nota al momento), porque la carga de un día solo puede crecer. La tarjeta dice «hasta ayer» o «con lo de hoy».
- Un día sin la pulsera **no es un día de descanso**: no cambia las medias (salvo que haya algún entreno, que sí cuenta).
- Zonas (Gabbett, 2016 [R14]): < 0,8 carga baja, 0,8–1,3 zona óptima, 1,3–1,5 precaución y > 1,5 riesgo alto. Tarjeta con el valor, su gráfica de 8 semanas y un consejo.

**Picos de distancia en una sola carrera** (Frandsen et al., 2025 [R76]):

- Cada carrera de las últimas 4 semanas frente a la más larga de sus 30 días anteriores: más de un 10 % es un pico moderado; más de un 30 %, alto; más del doble, muy alto. Sin carreras en esos 30 días, «vuelta tras un parón».
- La tarjeta dice hasta dónde alargar la próxima tirada (+10 % sobre la más larga del mes) y la carrera muestra un aviso si fue un pico.
- También se compara el volumen de los últimos 7 días con la media semanal de los 21 anteriores.

## 7. Carrera objetivo (`RacePredictor`)

**Lo que pones:** nombre, día y hora (la de allí: si viajas a otro huso, se conserva), distancia, desnivel positivo y negativo o el **GPX del recorrido**, temperatura y humedad, y tu objetivo de tiempo (opcional). El objetivo se lee según la distancia: «1:45» en una media es 1 h 45 min, y «45:30» en un 10K, 45 min 30 s. También vale con punto, coma o letras («1.45», «1h45», «45 min 30 s»), y debajo sale lo que se ha entendido y a qué ritmo. Si no es un tiempo posible (entre 2:10 y 20:00 /km) o es dudoso («1,5»), lo dice y no lo guarda.

**Predicción:**

1. Tiempo en llano con tu VDOT.
2. **Desnivel:** distancia equivalente en llano sumando cada tramo por lo que cuesta a igual esfuerzo, con la misma curva que el ritmo ajustado [R79]: subir un 4 % cuesta un 14 % más y bajar ayuda como mucho un 14 % (hacia el −9 %). Sin GPX, el desnivel se reparte en subidas y bajadas del 4 %.
3. **Calor:** temperatura + punto de rocío (Magnus; Alduchov y Eskridge [R78]) en °F y la tabla habitual de los entrenadores (hasta 100 °F nada; 150 °F, un 4,5 %; 180 °F, un 10 %; más, no correr a tope). En carreras de menos de 20 min cuenta la mitad; de 60 min o más, entera: el calor penaliza más cuanto más larga es la carrera (Ely et al., 2007 [R77]).
4. Con el GPX, **ritmo por km a esfuerzo constante**: el tiempo de cada km es proporcional a su coste.

**El tiempo del día de la carrera:** buscas la ciudad y la app usa Open-Meteo: la previsión si faltan 16 días o menos; si no, la media de ese día y hora en los tres años anteriores. Solo se envía la ciudad, nunca tu ubicación.

**Estrategia de carrera** (`RaceStrategist`):

- **El tiempo que persigue:** tu objetivo si lo has puesto; si no, la predicción. Si tu objetivo es más de un 2 % más rápido que lo que da tu forma, lo avisa.
- **Ritmo de cada km a esfuerzo constante:**
  - con el GPX, cada km pesa lo que cuesta su pendiente (la misma curva que el GAP);
  - sin GPX, todos igual; si has puesto desnivel, avisa de que no sabe dónde están las cuestas.
  - **Salida prudente:** el primer km un 1,5 % más lento; en media maratón y maratón, los dos primeros (2,5 % y 1,2 %).
  - El tiempo objetivo se reparte en proporción, así que los pasos cuadran con el total.
- **Notas por km:** salida (siempre «sal contenido», aunque baje), subida («mantén el esfuerzo, no el ritmo»), bajada y el último km. Los metros sueltos del final (97 m en una media, 195 m en un maratón) salen como «Meta», no como un km más.
- **Consejos:** de las subidas y del calor. Si el tiempo es la predicción, el calor ya va descontado; si es tu objetivo, avisa de que no.
- **En el Apple Watch:** un entreno con un paso por tramo.
  - **Sin calentamiento:** se empieza al cruzar la salida. Con uno por tiempo, el reloj pasaría solo al km 1 aunque la carrera no hubiera empezado.
  - Los km seguidos con ritmos a menos de 4 s/km se juntan en un tramo. Los de la salida van aparte y, si uno sube y otro baja, también entre sí.
  - Como mucho, 20 tramos. Si salen más, se juntan los vecinos más parecidos y, a igualdad, los más cortos.
  - El aviso de ritmo va de 5 s/km por debajo del km más rápido del tramo a 5 s/km por encima del más lento, así que nunca contradice la tabla.
  - Se programa el día de la carrera, una hora antes de la salida, y sustituye a lo que hubiera ese día y a cualquier estrategia anterior.
- **Tira de ritmos:** imagen con el ritmo y el tiempo de paso de cada km, con vista previa, para compartirla, guardarla en Fotos o imprimirla. En dos columnas si pasa de 22 filas.

## 8. Plan de entrenamiento y entrenos en el Watch (`PlanBuilder`, `WorkoutLibrary`)

**Cómo se construye el plan:**

- Hasta 24 semanas, de la actual a la de la carrera (si falta más, empieza más tarde), con 3 a 6 días por semana y el día de la tirada larga que elijas. Con menos de 28 km por semana caben menos de 6 (unos 5 km por salida: con 20 km, 4 días): con más, los rodajes serían demasiado cortos o el volumen subiría de golpe.
- Parte de tu volumen de las últimas 4 semanas: +5 % la primera, +8 % por semana después, una semana de descarga (−20 %) cada cuatro y un techo según la distancia (p. ej. 10K: ×1,25 y al menos 32 km).
- Fases: base (40 %), desarrollo (40 %), específica (20 %), afinamiento (una semana; dos para el maratón) y semana de la carrera.
- **Tirada larga, siempre la sesión más larga de la semana:** un 28–35 % del volumen o, si la carrera pide más, lo que toque para llegar a 8 km (5K), 12 (10K), 17 (media) o 29 (maratón) al acabar la fase específica, hasta el 45 % de la semana. Con techo por distancia (14, 18, 21 y 32 km) y **sin subir nunca más de un 10 %** sobre la más larga reciente (§6). Si al hacer el plan la de esta semana ya ha pasado, o la has corrido hoy, la siguiente crece desde lo que has corrido de verdad.
- **Si no se llega, se dice** (`shortfall`): cuando la más larga que queda en el plan no llega ni al 90 % de esos km ni a la distancia de la carrera, el plan avisa de hasta dónde llega y de cuánto convendría. Pasa, por ejemplo, con un maratón partiendo de 40 km por semana (25 km de 29). Cuenta también lo que ya has corrido en los 45 días de antes de la carrera, con un margen del 5 % porque el GPS se queda corto; las largas que te has saltado, no. Y dice qué lo arreglaría, probando a rehacer el plan cambiando una sola cosa cada vez: rehacerlo tal cual (si ahora corres más), salir más días por semana, darle más semanas (solo si con eso se llega: si no, aplazarías la carrera para nada) o, si nada de eso alarga la tirada, sumar antes más km.
- **Series a la medida de tus km** (`WorkoutLibrary.fitted`): cada sesión de calidad, con su calentamiento, ocupa como mucho un cuarto de la semana (el 30 % si solo hay una) y menos que la tirada larga. Se quitan series y, si ni así, se acortan: con 37 km por semana, los 6 × 1 km se quedan en 4 × 800 m. Con muy pocos km hay una sola sesión de calidad o un rodaje con progresiones.
- **La descarga descarga:** un 20 % menos que lo que sumó de verdad la semana anterior, también en las series (un tercio menos). El afinamiento baja igual, desde lo que suma la semana mayor.
- Calidad según fase y distancia: cuestas, fartlek y tempo en la base; series a ritmo I y umbral en desarrollo; repeticiones, ritmo de carrera y ritmo M en la específica; tramos cortos a ritmo en el afinamiento. Se alargan semana a semana.
- **Los días antes de la carrera**, caiga en el día de la semana que caiga: sin tirada larga en los cinco últimos (un rodaje de 8 km como mucho), nada dos días antes, un trote de 20 min la víspera y, ese día, solo la carrera.
- Hace falta saber tu VDOT (alguna carrera reciente con FC o una marca de 3 km o más). Si no se sabe, lo dice y no crea nada.
- **Si editas la carrera:** el nombre, el objetivo, el recorrido o el tiempo previsto ponen al día solos los ritmos de carrera de lo que queda. Si cambias el día o la distancia, avisa de que hay que rehacer el plan.
- Cada sesión se marca como hecha (una carrera ese día con al menos el 70 % de la distancia prevista), a medias, saltada, hoy o pendiente.

**El plan se adapta** (`PlanAdapter`): propone cambios y nunca los aplica solo. Cada propuesta enseña lo que tocaba y lo que quedaría (`PlanAdjustment.changes`), con la forma de cada entreno a la misma escala, para que el cambio se vea antes de leerlo. Con «Cambiar» se hacen (y ese día se pueden deshacer); con «Ahora no» no vuelven a salir. En Correr salen todos; en Hoy, los del día. Las propuestas esperan a que lleguen los datos de la noche, y una sesión cambiada hoy no se vuelve a recortar hoy.

- **Recuperación en rojo:** hoy, como mucho, un trote muy suave, siempre más corto que lo que tocaba y de 30 min como mucho.
  - Si tocaba una sesión de calidad, va al primer día libre de la semana sin otra sesión dura ni el día antes ni el después, y nunca a menos de tres días de la carrera. El trote de hoy sustituye al rodaje que quedaba esa semana, así que no hay ni más días ni más km.
  - Si no queda ningún rodaje, o si la sesión ya venía de otro día, hoy se descansa.
  - Si no cabe, se queda fuera y hoy toca solo el trote. La tirada larga no se recoloca: quedaría pegada a las sesiones duras.
- **Recuperación en amarillo, con una sesión de calidad:** versión corta, con un tercio menos de series o de tiempo y los mismos ritmos.
- **Sesión de calidad saltada** en los últimos tres días: a un hueco de la misma semana con las mismas reglas.
  - Nunca hoy si estás en rojo o ya has corrido; si estás en amarillo, hoy va en versión corta.
  - Si la víspera o después, un día sin sesión, corriste al menos el 70 % de su distancia, se da por hecha.
- **VDOT nuevo** (1 punto o más de diferencia con el del plan): ritmos al día en todo lo que queda por hacer. Se rehace cada entreno con sus mismos números (series, distancias, tiempos), que van en su identificador. Con «Ahora no», no vuelve hasta que tu VDOT cambie otro punto.
- **El día de la carrera** no propone nada.
- Tras un cambio, «Actualizar en el Watch» vuelve a mandar las dos próximas semanas, y las esferas enseñan ya la sesión nueva.
- **Si el Watch se queda atrás, avisa** (`WatchPlan`): la app recuerda lo último que mandó y lo compara con el plan y la carrera de ahora. Da igual por qué ha cambiado: una propuesta aceptada o deshecha, la carrera editada o aplazada, el plan rehecho o tu forma (si el tiempo previsto cambia más de un 2 %). «El Apple Watch no está al día» sale en Correr, también los días siguientes, hasta que lo actualices o lo cierres; en Hoy, solo si cambia lo de hoy. Lo que mandó una versión que aún no lo apuntaba se reconoce en el propio reloj, por el día y el nombre de cada entreno; si lleva todas las sesiones del plan hasta su último entreno, los días libres entre medias se apuntan como descansos, y el tiempo que persigue la estrategia, en cuanto se calcula tu forma. Si un cambio toca un día del que no se sabe qué lleva el reloj, tras aceptarlo se puede mandar igualmente. La estrategia de una carrera ya corrida no cuenta: ni la de ayer ni la de hoy, si has corrido al menos el 70 % de su distancia (el calentamiento, aparte, no).

**Entrenos estructurados:**

- Calentamiento, bloques que se repiten (trabajo y recuperación) y vuelta a la calma, con objetivo de distancia o de tiempo.
- Cada paso lleva un rango de ritmo (±5 s/km) de tus ritmos del VDOT o una zona de FC; el ritmo de carrera sale de la predicción o de tu objetivo.
- **En el Watch (WorkoutKit):** «Mandar al Apple Watch» programa el entreno para su día en Entreno › Programados, con avisos de ritmo (rango de velocidad) o de zona. Desde el plan se mandan las sesiones que quedan por hacer en las dos próximas semanas y, el día de la carrera, tu estrategia (§7), siempre con tu forma de ahora. Si el reloj ya llevaba una estrategia y has aplazado la carrera, pasa al día nuevo aunque falte más de dos semanas. Las sesiones del plan van marcadas en su identificador: volver a mandarlo las sustituye todas, también las de días que se han quedado libres, y quita lo ya pasado; borrar el plan las quita del reloj. Un entreno suelto de un día con sesión del plan se sustituye al volver a mandarlo; los de otros días se quedan. En el modo demostración no se manda nada. «Vista previa» enseña cómo quedará en el reloj.
- También hay entrenos sueltos con tus ritmos: rodajes, tirada larga, tempo, umbral, series, repeticiones, cuestas, fartlek, progresivo y ritmo M.

## 9. Segmentos propios (`SegmentMatcher`)

**Crear uno:** en una carrera con GPS, eliges el inicio y el final (al menos 200 m) sobre el mapa y le pones nombre. Se guarda su trazado (un punto cada 10 m), longitud y desnivel.

**Pasadas:**

- En el sentido en que lo corriste: pasar a menos de 30 m de la salida y después de la llegada, recorriendo entre el 80 y el 130 % de su longitud, y sin separarte más de 40 m del tramo (se toleran fallos del GPS en un 10 % de los puntos de control, uno cada 50 m).
- De cada pasada: tiempo, ritmo y FC media. En el segmento, tus 10 mejores y la evolución; en cada carrera, tu posición y lo que te separa de tu mejor.
- Solo se lee la ruta de las carreras cuyo recuadro contiene el segmento, y cada carrera se revisa una vez por segmento (`segment_scan`); al crearlo se buscan en todo el historial.

## 10. Zapatillas

**Cuántos km lleva un par:**

- Los que ya tenían al añadirlas más los de sus carreras.
- En cada carrera cuenta el par elegido o, si no hay, el predeterminado que ya tenías ese día.
- El límite por defecto es de 700 km.

**Dónde se guardan:**

- La lista va en `app_state` (`shoes`).
- La elección de cada carrera va en su anotación (`shoeID`).

## 11. Análisis con IA

**Cómo funciona:**

- Es una sola petición, con salida estructurada:
  - titular y resumen;
  - 2–3 puntos fuertes;
  - 1–3 aspectos a mejorar con una acción cada uno;
  - la próxima sesión.
- Sus hechos se calculan con `RunFacts`:
  - la carrera: cifras, parciales, vueltas, series detectadas, marcas y récords nuevos, subidas, técnica, tiempo y comparación de dispositivos;
  - el contexto: VDOT y ritmos, km de las últimas 4 semanas, forma y fatiga;
  - lo tuyo: la recuperación de ese día, tu RPE y tus notas, marcadas como dato.

**Privacidad:**

- **Nunca se envían coordenadas.**
- El resultado se guarda en `report` (`ai_run`) y no se repite salvo que pidas volver a analizar.
- En el modo demostración se muestra un texto de ejemplo sin llamar a ninguna IA.

## 12. Privacidad

**Qué sale del iPhone:**

- La ruta y los datos de cada carrera no salen de él.
- Excepto el GPX, que exportas tú.
- Para el tiempo de la carrera objetivo, el nombre de la ciudad (a la búsqueda de Open-Meteo) y sus coordenadas con la fecha (a su previsión o archivo). Nunca tu ubicación.
- Los entrenos que mandas al Watch van a tu reloj (WorkoutKit), no a ningún servidor.

**La salida de cada carrera:**

- Se guarda redondeada (~100 m) en la caché, solo para encontrar carreras por la misma zona.

## 13. Limitaciones

**Estimaciones y valoraciones:**

- El VO₂ máx. estimado y el VDOT son estimaciones: mejoran con carreras de ritmo constante y con alguna marca a tope.
- Las valoraciones de técnica son orientativas. Dependen de la talla y del ritmo, así que conviene compararlas contigo mismo en «Tendencias» y «Carreras parecidas».
- La predicción con calor usa una tabla empírica; la de desnivel, la curva empírica de Strava a igual frecuencia cardiaca. Son una guía para repartir el esfuerzo, no una garantía.
- El plan es una propuesta genérica bien construida, no un entrenador: si te duele algo o duermes mal varios días, manda la recuperación.
- La detección de series necesita que los tramos rápidos se distingan claramente (recuperaciones al menos un 25 % más lentas); un fartlek muy suave o series con recuperación flotante pueden no detectarse. Una pausa larga en mitad de una serie la parte en dos.

**Datos que dependen de la fuente:**

- Sin el Watch no hay mapa, altitud ni series de dinámica: se usan los parciales y medias de la Fitbit.
- El tiempo solo llega en entrenos al aire libre del Watch.

## 14. Siguientes pasos posibles

**Entrenamiento:**

- Que el riesgo de lesión alto también recorte el plan (ahora lo hacen la recuperación, lo que te saltas y tu VDOT).
- Entrenos de fuerza y movilidad para corredores dentro del plan.

**Comparar y predecir:**

- Predicción con el viento previsto y la altitud de la carrera.
- Segmentos sugeridos: los tramos que más repites, sin tener que crearlos.

**Prevención de lesiones:**

- Aviso en Hoy (y notificación) cuando el cociente de carga pasa de 1,5 o hay un pico de distancia.
