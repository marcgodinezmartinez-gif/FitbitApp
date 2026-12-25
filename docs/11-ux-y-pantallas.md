# 11 · Experiencia de usuario, diseño y pantallas

La estética es un **objetivo principal**: la app debe verse y sentirse claramente mejor que la app oficial de Google Health. Se diseña **solo para iPhone** con SwiftUI y el lenguaje visual de iOS 26 (Liquid Glass).

## 1. Principios

1. **Diez segundos**: al abrir la app, la pantalla «Hoy» explica el día sin tocar nada: una esfera, un consejo y su porqué.
2. **Una cosa manda en cada pantalla**: arriba, una pieza grande (la esfera, una cifra, un mapa) y debajo lo demás, de más a menos importante. Pocas palabras: lo que se puede dibujar no se escribe.
3. **Cada número lleva su contexto**: su rango habitual, su meta o el anterior, dibujado al lado. «¿Qué es?» y «¿Por qué hoy es así?», a ≤ 2 toques (RNF-ACC-07).
4. **Honestidad**: calibración, confianza y datos pendientes siempre visibles; nunca una cifra inventada (RNF-CAL-02).
5. **El color informa y nunca va solo**: verde, amarillo y rojo son de la recuperación y de lo que va bien o mal; el morado, del sueño; el azul, de la carga y de correr, y el naranja, del estrés. Siempre con su etiqueta o su forma (● ◆ ▲, RNF-ACC-02). Los botones, los enlaces y lo elegido van en un tono neutro, que no significa nada.
6. **Sin culpa y sin diagnósticos**: «Hoy toca recuperar», nunca «Has fallado»; vocabulario del doc. 12 (RL-02).
7. **Oscuro primero**: tema oscuro por defecto (uso al despertar y al acostarse), tema claro igual de cuidado.
8. **Identidad propia**: un buen reloj de instrumentos. Es el mismo lenguaje que las esferas del Apple Watch, no la imagen de WHOOP (RL-61).

## 2. Dirección de arte

| Elemento | Especificación |
|---|---|
| Ambiente | Casi negro, con una luz del color de la métrica detrás de la cabecera que dice cómo estás antes de leer nada. El resto, sobrio: color solo donde hay información |
| Esferas | La pieza de las pantallas principales: una placa de metal cepillado con una escala de marcas finas que se encienden hasta el valor, una aguja en la lectura, un bisel por tramos (las tres zonas, las sesiones de la semana) y la cifra en el centro. Dentro caben subesferas (el sueño y la carga, en Hoy) y, en las esquinas, datos cortos como las complicaciones de un reloj |
| Cifras | SF Pro Rounded, grandes y tabulares, con la unidad más pequeña y en gris. Al cambiar, cuentan hasta su valor |
| Tarjetas | Sobre fondo sólido, sin sombras: esquinas de 24 pt y un filo de luz. La que pide una decisión lleva un tinte |
| Materiales | Liquid Glass solo en lo que flota: la barra de pestañas, las de navegación, las hojas y sus botones. Nunca debajo del texto del contenido |
| Iconografía | SF Symbols |
| Gráficos | Swift Charts, con la forma que pide el dato: barras desde cero para cantidades; línea con la banda de lo habitual para lo que varía poco; una escala con su punto para una medida suelta. Marcas finas, rejilla apenas visible, un solo eje y, al pasar el dedo, el valor de ese punto |
| Movimiento | Las marcas se encienden y las cifras cuentan a la vez al abrir (≈ 0,9 s); al tocar una tarjeta, crece hasta ser su pantalla. Con «Reducir movimiento», todo aparece ya puesto |
| Háptica | Suave al completar la sincronización y al cambiar de día o de punto en una gráfica; marcada al acabar algo |
| Icono de app | La misma esfera, reducida a lo que se reconoce en pequeño: las marcas encendidas en verde y la aguja ([`icono.svg`](icono.svg)), con sus variantes oscura y tintada de iOS |

Referencias de inspiración (solo para calidad, no para copiar): WHOOP, Apple Fitness y Salud, Oura, Bevel, Gentler Streak.

## 3. Arquitectura de información

```mermaid
flowchart TB
    subgraph Tabs["Barra de pestañas (Liquid Glass)"]
        HOY["Hoy"]
        SAL["Salud: sueño, vitales y actividad del día"]
        TEN["Tendencias"]
        COR["Correr: entreno, progreso y carreras"]
        COA["Coach"]
    end
    MAS(("+ Acciones"))
    HOY --> PER["Perfil"]
    HOY --> SUE["Sueño"]
    HOY --> REC["Recuperación"]
    HOY --> CAR["Carga"]
    CAR --> ACT["Actividad · Carrera (mapa, parciales)"]
    HOY --> ANA["Análisis del día"]
    SAL --> EDA["Edad fisiológica y VO₂ máx."]
    COR --> PLN["Plan de entrenamiento · carrera objetivo · estrategia"]
    COR --> ACT
    HOY --> PLS["Plan semanal (F3)"]
    SUE --> PLA["Planificador de sueño"]
    TEN --> CAL["Calendario por recuperación"]
    TEN --> INF["Informes semanales / mensuales"]
    MAS --> NAC["Iniciar / registrar actividad"]
    MAS --> DIA["Diario"]
    MAS --> FUE["Registrar fuerza (F3)"]
    MAS --> RES["Respiración guiada (F3)"]
    DIA --> IMP["Impacto de hábitos (F3)"]
    PER --> CON["Fuentes de datos: Fitbit Air (Google Health) · Apple Watch (Apple Health) · última sincronización · Desconectar"]
    PER --> AJU["Ajustes: tema y avisos"]
    PER --> CIA["Coach IA: proveedor (Claude/Gemini), clave, modelo, límite de gasto"]
    PER --> PRI["Privacidad: exportar, borrar todo"]
    PER --> MET["Cómo calculamos"]
```

El botón flotante **«+»** agrupa las acciones de registro. El Coach también se abre desde cualquier detalle con su contexto (RF-COA-17).

## 4. Pantalla «Hoy»

```
┌──────────────────────────────────────────┐
│ (◯)              Hoy ⌄               (+) │
│             jueves 24 dic                │
│             ·  ' ▲ ' '  ·                │
│         ● '   RECUPERACIÓN  ' │          │
│        '          33 %        │          │
│        '     ▲ Baja · ayer 22 │          │
│        ' (SUEÑO)    (CARGA)  '           │
│         '  85 %       3,6   '            │
│          ' 7 h 15 ›  de 21 ›'            │
│  21:45      ' · . ◆ . · '      8,6–11,6  │
│  a la cama                carga objetivo │
│                                          │
│ ┌──────────────────────────────────────┐ │
│ │ Hoy toca recuperar                   │ │
│ │ Respiras más rápido de lo habitual y │ │
│ │ te han faltado 1 h 52 min de sueño.  │ │
│ │ ✦ Analizar mi día                  › │ │
│ └──────────────────────────────────────┘ │
│ ┌ Tu plan de hoy ──────────────────────┐ │
│ │ Tocaba  ▁█▁█▁█▁   Propuesta  ▂▂▂▂    │ │
│ │ Viernes 25   Descanso → Fartlek      │ │
│ │ (Cambiar) (Ahora no)                 │ │
│ └──────────────────────────────────────┘ │
│   Tu semana · Tu día · Constantes ·      │
│   Plan semanal · Mi panel · Fuentes      │
└──────────────────────────────────────────┘
   Hoy    Salud    Tendencias    Correr    Coach
```

- **La esfera** responde «¿cómo estoy?»: las marcas llegan hasta tu recuperación, el bisel enseña las tres zonas y cuál es la de hoy, y dentro van el sueño (con lo que dormiste) y la carga (con un arco en el objetivo, que se sigue viendo aunque lo pases). Las esquinas adelantan «¿qué hago?»: la hora de acostarse y la carga objetivo. Todo se abre al tocarlo.
- **El consejo**, con el motivo en una frase: plantillas deterministas y gratuitas, o redactado por el Coach si está activado (RF-COA-05). Desde las siete de la tarde dice también a qué hora acostarte y cuánto dormirás.
- **La propuesta del plan** (doc. 18 §8) enseña lo que tocaba y lo que se propone con la forma de cada entreno a la misma escala de tiempo, y los demás días que cambian, en una línea.
- **Tu semana**: la recuperación de siete días, con su altura, su color y su forma; al tocar uno se abre ese día. También se cambia de día deslizando o desde el título.
- **Tu día**: una línea de tiempo con el sueño, el estrés en reposo, los entrenos y la hora de acostarse. Lo que aún no ha pasado no se dibuja.
- **Constantes de la noche**: cada una en su escala, con la banda de lo habitual en ti; la que se sale lo dice con texto y con color.
- **«Mi panel»**: tarjetas de métricas elegibles y reordenables con los últimos siete días; cada una abre su tendencia.
- **Las fuentes**, en una línea al final. Al abrir la app o volver a ella se sincronizan las dos sin tocar nada (RF-SYN-09).
- Las actividades muestran su fuente: ⌚ Apple Watch, ◉ Fitbit Air o las dos si se han fusionado (RF-FUS-01/03).
- **Sin la noche**, la esfera se queda apagada con «esperando tu noche» y no hay consejo, constantes ni hora de acostarse; sin algún dato, «—».
- **Con letra grande**, el sueño y la carga salen de la esfera a sus tarjetas y los datos de las esquinas pasan debajo.

## 5. Pantallas de detalle

| Pantalla | Contenido | Fase |
|---|---|---|
| **Sueño** | Rendimiento de sueño y submétricas con banda óptimo/suficiente/bajo (suficiencia con desglose de la necesidad, eficiencia, constancia), hipnograma, tiempo por fase y % reparador, latencia, despertares, FR, deuda y siestas. Debajo de la necesidad, «¿La base no es la tuya? Cámbiala» y, cuando tus noches apuntan a otra, la propuesta de usarla (doc. 05) | F1 / F2 |
| **Planificador de sueño** | «Alcanzar mi necesidad» (hora de despertar por día y objetivo 100/85/70 %) o «Mejorar mi constancia»; hora recomendada, recordatorio y alarma opcional (AlarmKit) | F2 / F3 |
| **Recuperación** | Puntuación y zona; contribución de cada componente frente a tu base (barras divergentes); tendencia de 30 días; carga objetivo; confianza y calibración | F1 |
| **Carga** | Carga y objetivo; minutos por zona; curva de FC del día; actividades con su carga; carga aguda y crónica | F1 / F2 |
| **Actividad** | Tipo, duración, FC media/máx., curva de FC por zonas, carga, RPE editable, notas y fuentes (con aviso si las dos pulseras no coinciden) | F2 |
| **Carrera** (Apple Watch) | Mapa de la ruta coloreado por ritmo o zona de FC; distancia, tiempo, ritmo medio y parciales por km; desnivel; cadencia, potencia, zancada, oscilación vertical y contacto con el suelo; FC por zonas y carga; FC de recuperación a 1 min; esfuerzo de Apple y tu RPE (RF-ENT-08); **pulso del Watch y de la Fitbit** superpuestos con su diferencia media (RF-FUS-10) | F2 |
| **Análisis del día** | Titular; 3–5 claves con su tono (positivo ◆, a vigilar ▲); tus actividades; «Esta noche» y «Mañana»; «Datos usados» con su fuente; hasta qué hora hay datos; «Seguir preguntando» al Coach (F3) | F2 / F3 |
| **Fuentes de datos** | Fitbit Air (Google Health) y Apple Watch (Apple Health): estado, última sincronización, qué aporta cada una, preferencia de FC en entrenamientos, cuánto se parece el pulso de los dos en tus últimas carreras y «Cómo evitamos duplicados» (RF-FUS-07, RF-FUS-10, RF-CON-09) | F2 |
| **Salud** | Vitales nocturnos con tu rango habitual y avisos; estrés del día (0–3); edad fisiológica y ritmo de envejecimiento (F3) | F2 / F3 |
| **Tendencias** | Métrica y periodo (7 d – 1 año), medias móviles, comparación de dos métricas, calendario coloreado por recuperación, informes. Hábitos: «Aún es pronto para saberlo» hasta que hay días suficientes; después, solo se da por bueno un efecto muy difícil de explicar por casualidad (doc. 05) | F2 |
| **Plan semanal** | Objetivos, progreso, revisión del viernes | F3 |
| **Diario** | Preguntas rápidas de ayer por temas, con respuestas de un toque (sí/no, cantidad, 1–5; al tocar otra vez, sin responder), cuántas llevas y una nota. Se guarda al salir | F2 |
| **Impacto de hábitos** | Efecto de cada hábito en tu recuperación (± puntos, IC, días) | F3 |
| **Coach** | Chat en *streaming*, preguntas sugeridas, «Datos usados», etiqueta de IA con proveedor y modelo, coste estimado del mes | F3 |
| **Tus datos** | Fecha de nacimiento, sexo, altura, peso, FC máxima (de dónde sale la que se usa y, si en dos entrenos la has pasado, «Tu pulso ha llegado a 193 lpm · Usar 193 lpm»), «Horas que necesitas» (por tu edad o las tuyas) y hora de despertar | F1 / F2 |
| **Privacidad** | Exportar todo en un archivo; «Incluir en la copia de iCloud» (desactivada de serie), con lo que vuelve y lo que no al cambiar de iPhone; «Borrar todos los datos», con «Borrando tus datos…» mientras termina | F1 / F2 |
| **Ajustes del Coach** | Proveedor (Claude o Gemini) y modelo, clave de cada uno (se guarda en el Llavero), «Probar conexión», confirmación de nivel de pago en Gemini, límite diario, modo solo educativo, memoria | F3 |

## 6. Onboarding (≤ 3 min, RNF-ACC-08)

1. Bienvenida: la esfera de Hoy encendiéndose y lo que hace la app en tres líneas.
2. Aviso breve: bienestar, no medicina; tus datos se quedan en tu iPhone.
3. Perfil: fecha de nacimiento, sexo (o «prefiero no decirlo»), altura, peso, deportes, hora habitual de despertar.
4. **Conectar Google Health**: divulgación → consentimiento de Google en el navegador del sistema → vuelta a la app (RF-CON-01). Si falta el perfil de Google Health, guía para configurarlo (RF-CON-08).
5. **¿Corres con Apple Watch?** (opcional): «Conectar Apple Health» abre la hoja de permisos de iOS solo con los tipos de lectura necesarios (RF-CON-06). Se puede hacer más tarde desde Ajustes › Fuentes de datos.
6. Permiso de notificaciones (explicando cuáles).
7. Importación del historial con animación de progreso («Hemos encontrado 86 noches y 23 carreras»). Con ≥ 4 noches válidas, la recuperación ya está disponible.
8. Primer «Hoy» (con estados de calibración si faltan datos). Sugerencia de añadir el *widget*.

## 7. Estados especiales (en todas las pantallas de métricas)

| Estado | Mensaje de ejemplo | Acción |
|---|---|---|
| Calibrando | «Estamos conociendo tu cuerpo: 2 de 4 noches» | Explicación |
| Abriendo la app | «Preparando tu día…» (solo la primera vez: después se enseña al instante lo último que se calculó) | — |
| Buscando la noche | Al abrir la app, mientras Google contesta: «Buscando tu noche…», con la rueda girando | «Ver ayer» |
| Esperando la noche | Google ha contestado y no está: «Aún no ha llegado tu noche. La pulsera envió datos por última vez ayer a las 23:10. Abre Google Health para que envíe la noche y vuelve: aparecerá aquí sola.» Mientras tanto, sin consejo del día, vitales ni hora de acostarse | Botón «Abrir Google Health» (enlace universal documentado `https://www.fitbit.com/in-app/today`; al abrirse, Google Health sincroniza la pulsera si está cerca) y «Ver ayer» |
| Falta la VFC de la noche | «Tu sueño ya está. La VFC y el pulso en reposo suelen llegar unos minutos después, y con ellos tu recuperación.» | «Ver ayer» |
| Dato de otro día en «Mi panel» | «de ayer», «del lunes» en lugar de la diferencia con lo habitual | — |
| Apple Health sin datos | «No vemos entrenamientos del Apple Watch. Si corres con él, revisa Salud › Compartir › Apps › {app}.» | Ayuda paso a paso (iOS no revela si se denegó el permiso) |
| Fuentes que no coinciden | «En esta carrera, la FC del Apple Watch y la de la Fitbit Air difieren. Usamos la del Watch.» | Cambiar la preferencia (RF-FUS-07) |
| Datos antiguos | «Última actualización hace 9 h» | *Pull-to-refresh* |
| Sin noche (desde la una) | «Hoy no ha llegado tu noche. Si dormiste con la pulsera, abre Google Health para que la envíe. Si no la llevabas, hoy no hay recuperación.» | Botón «Abrir Google Health» |
| Confianza baja | «Datos parciales (58 % de la noche)» | Detalle del motivo |
| Reconectar | Arriba del todo en Hoy: «Vuelve a conectar Google Health», con lo que deja de llegar mientras tanto | Botón de reconexión (1 toque) |
| Sin conexión | «Sin conexión: mostrando datos guardados» | — |

## 8. Notificaciones (locales)

| ID | Disparador | Ejemplo | Por defecto | Fase |
|---|---|---|---|---|
| NOT-01 | Recuperación calculada (en segundo plano) | «Tu recuperación de hoy está lista» (cifra solo si lo activas) | Activada | F1 |
| NOT-02 | Hora de acostarse (planificador) | «Para dormir 8 h 20 min, acuéstate en 30 min» | Activada si usas el planificador | F2 |
| NOT-03 | Carga objetivo alcanzada (tras sincronizar) | «Has alcanzado tu carga objetivo de hoy» | Desactivada | F2 |
| NOT-04 | Vitales fuera de rango | «Tus métricas nocturnas están fuera de tu rango habitual. Tómatelo con calma.» | Activada | F2 |
| NOT-05 | Informe disponible: el lunes, en cuanto ha llegado entero el domingo, o el martes si no llega | «Tu informe semanal está listo» | Activada | F2 |
| NOT-06 | Sin datos 24 h | «No llegan datos desde ayer. ¿Está cargada y sincronizada la pulsera?» | Activada | F1 |
| NOT-07 | Conexión con Google caducada/revocada | «Vuelve a conectar Google Health» | Siempre | F1 |
| NOT-08 (sin hacer) | Recordatorio del diario | «¿Cómo fue ayer? 3 preguntas rápidas» | Desactivada | F2 |
| NOT-09 | Estrés alto sostenido | «Llevas un rato con estrés alto. ¿Un minuto de respiración?» | Desactivada | F2 |
| NOT-10 (sin hacer) | Resumen de estrés / análisis del día (RF-ANA-05) | «Tu análisis de hoy está listo: buen día de carga. Acuéstate entre 23:00 y 23:20» | Desactivada | F2/F3 |
| NOT-11 | Plan semanal | «Vas al 60 % de tu plan semanal» (viernes) | Activada si hay plan | F3 |
| NOT-12 | Carrera nueva del Apple Watch importada (en segundo plano o al abrir, RF-SYN-11) | «Carrera de 8,2 km importada · carga 13,4» | Activada | F2 |

Reglas: máximo 3 no críticas al día, horas de silencio (22:30–07:00 salvo NOT-01 y NOT-02) y sin cifras en la pantalla de bloqueo salvo que lo actives. Con la app cerrada, NOT-01 y NOT-04 no salen hasta media hora antes de tu hora habitual de despertar: si te desvelas de madrugada, la pulsera puede haber enviado media noche. Las que dependen de datos nuevos solo pueden salir cuando iOS ejecuta la tarea en segundo plano o al abrir la app (doc. 10 §6).

## 9. Sistema de diseño

### 9.1 Tokens de color

| Token | Uso | Oscuro | Claro |
|---|---|---|---|
| `recoveryHigh` | Recuperación alta (67–100) y lo que va bien | `#3DDC84` | `#157F3B` |
| `recoveryMedium` | Recuperación media (34–66) y lo que hay que vigilar | `#FFD23F` | `#8A6A00` |
| `recoveryLow` | Recuperación baja (0–33) y lo que va mal | `#FF5C5C` | `#B3261E` |
| `strain` | Carga y todo lo de correr | `#4BB6F2` | `#005DA0` |
| `sleep` | Sueño | `#A57AFE` | `#7435D9` |
| `stress` | Estrés y calor | `#FF9F43` | `#A65A00` |
| `vital` | Las constantes de la noche (VFC, pulso en reposo, respiración, oxígeno, temperatura) en las gráficas: neutro, para que la línea no parezca decir si van bien o mal | `#AEBACB` | `#4A5563` |
| `accent` | Botones, enlaces y lo elegido: neutro, no significa nada | `#F5F6F8` | `#0B0D10` |
| `bg` / `surface` / `nested` | Fondo, tarjeta y lo que va dentro de ella | `#050608` / `#14161B` / `#1F2229` | `#F2F3F6` / `#FFFFFF` / `#F2F3F6` |
| `track` / `band` | Carril vacío de un medidor y banda de lo habitual | blanco al 11 % / 24 % | negro al 9 % / 18 % |
| `textPrimary` / `textSecondary` | Texto | `#F5F6F8` / `#9BA1AC` | `#0B0D10` / `#5B616B` |
| `onColor` | Texto encima de un color de la paleta | `#07080A` | `#FFFFFF` |
| Fases del sueño | Profundo, ligero y REM, del más intenso al más claro; despierto, en otro tono | `#6B45E6` · `#A57AFE` · `#DCCBFF` · `#FFAA80` | `#37137E` · `#7038D2` · `#A183E3` · `#C2571B` |

Los pares de texto cumplen RNF-ACC-03 (4,5:1 o más) en los dos temas. El morado y el azul, y las fases del sueño entre sí, se distinguen también con daltonismo (diferencia ≥ 8 en OKLab, comprobada con un validador). En el tema oscuro los colores son claros: encima no va texto blanco (sobre el verde se quedaría en 1,8:1), sino `onColor`.

### 9.2 Tipografía y espaciado

- Cifras protagonistas: SF Pro Rounded (92 pt en la esfera de Hoy, 44–68 en las demás cabeceras, 22–28 en las tarjetas); el resto, los estilos del sistema con tipo dinámico. Nada por debajo de 12 pt salvo los rótulos dibujados dentro de una gráfica.
- Los títulos de bloque van fuera de las tarjetas (`title2`) y los de tarjeta, dentro (`headline`); siempre en minúscula de frase.
- Retícula de 4/8 pt; margen lateral de 16; 12 entre tarjetas y 32 entre bloques; radio de 24 en las tarjetas y 16 en lo que va dentro.

### 9.3 Componentes

Todos en `App/DesignSystem`. Para cada tipo de dato, su pieza:

| Si el dato es… | Pieza |
|---|---|
| Lo principal de la pantalla, en una escala que se entiende (0–100 %, 0–21, los km de la semana) | `Dial`, con `DialStage` (esquinas), `SubDial` y `DialArc` (tramos del bisel) |
| Una medida suelta frente a lo habitual en ti | `RangeMeter`, `VitalMeterRow` |
| Cuánto llevas de una meta | `ProgressMeter`; en marcas, `TickMeter` |
| De qué se compone algo | `ShareBar` con su `ShareLegendItem` |
| Más o menos que un punto medio | `DivergingBar` |
| Minutos en cada zona de FC | `ZoneBar`, `ZoneRows` |
| Cómo ha ido con los días | `TrendChart` (línea con su banda) o `DayBars` (cantidades); en pequeño, `Sparkline` y `BandSparkline` |
| La noche | `SleepDial` y `Hypnogram` |
| El día | `DayTimeline` |
| Un entreno | `WorkoutShape`: cada paso, una barra tan ancha como lo que dura y tan alta como su intensidad |

Y para armar la pantalla: `Card` (con `tint` si pide una decisión), `SectionTitle`, `SectionHeader`, `Measure` en `MeasureGrid`, `DataRow`, `Pill`, `Callout` (avisos y propuestas), `StateCard` (estados especiales), `Skeleton` (mientras carga, en vez de una rueda), `ChipRow`, `AppForm` (editores) y los estilos `.primary` y `.pressable`.

Como no hay Mac (sin vistas previas de Xcode), cada pantalla se revisa en las capturas que saca el simulador en CI, en oscuro, en claro y con letra grande, y en el iPhone vía TestFlight.

Para revisar una pantalla de arriba abajo, el *workflow* **iOS** se lanza con *páginas* (8, por ejemplo): la app recorre cada pantalla con los datos de ejemplo, en español de España, y [`scripts/join_screenshots.py`](../scripts/join_screenshots.py) une las páginas en una sola imagen. Al nombre de una pantalla se le puede añadir `-claro` (tema claro) o `-grande` (letra muy grande).

### 9.4 Checklist de revisión de diseño (antes de dar por terminada una pantalla)

- [ ] Solo tokens y piezas del sistema de diseño (RNF-EST-01).
- [ ] Se entiende en 10 s: una cosa manda y hay una sola acción principal.
- [ ] Cada cifra lleva su contexto, y toda marca que se enciende mide algo que se entiende.
- [ ] No se repite un dato que ya está a la vista ni hay párrafos de letra pequeña.
- [ ] Estados vacío, cargando, error y calibrando diseñados.
- [ ] Animaciones sin tirones (RNF-EST-02) y con «Reducir movimiento».
- [ ] Contraste y VoiceOver verificados.
- [ ] Probado en oscuro, claro y con letra grande.

## 10. *Widgets*, pantalla de bloqueo y Live Activities

| Elemento | Contenido | Fase |
|---|---|---|
| *Widget* pequeño (inicio) | La recuperación en su esfera (cien marcas, la aguja y las tres zonas en el bisel) y, en las esquinas, el sueño y la carga | F2 |
| *Widget* mediano (inicio) | La esfera y, a su lado, qué toca hoy, tu carga frente al objetivo, el sueño y la hora de acostarte | F2 |
| Pantalla de bloqueo | Circular (la recuperación, con la zona dicha por su forma) y rectangular (los tres valores y la hora de acostarte); modo StandBy | F2 |
| Live Activity / Dynamic Island | Entrenamiento en curso: el cronómetro en grande y tu carga del día con su objetivo (zona y FC, cuando haya FC en vivo) | F3 |

Se dibujan en `Shared/WidgetViews.swift`, con los colores y las esferas de la app, y se comprueban en las capturas (pantalla `widgets`) en oscuro, en claro y teñidos. Todos respetan el ajuste de privacidad de la pantalla de bloqueo (RF-WID-04). A las 04:00 las cifras dejan de ser de hoy: hasta que llega la noche enseñan «—» y «Aún no ha llegado tu noche». Las cifras de ejemplo solo salen en la galería de *widgets*.

> **Implementación en la v0.1:** la Live Activity se abre con *Hoy › + › Empezar entrenamiento* y muestra el tipo de actividad, el cronómetro (lo dibuja el sistema, sin actualizaciones) y la carga del día al empezar con su objetivo. La FC en vivo espera al *spike* de la emisión por Bluetooth (RF-ENT-07). Al terminar se valora el RPE y se guarda como actividad manual; si es de fuerza, se abre el registro de series. Si el Apple Watch o la Fitbit ya grabaron esa misma sesión (mismo tipo y solapada al menos a la mitad), el RPE, las notas y las series se anotan en ella en lugar de duplicarla, para no contar dos veces la carga.

### 10.1 Dónde está cada función nueva (v0.1)

| Función | Dónde |
|---|---|
| «Mi panel» | Al final de Hoy; «Editar» elige y ordena las tarjetas; cada una abre su tendencia |
| Plan semanal | Hoy › + › Plan semanal y tarjeta en Hoy mientras hay plan; aviso NOT-11 el viernes |
| Registro de fuerza | Hoy › + › Registrar fuerza, y en el detalle de cualquier actividad de fuerza |
| Respiración guiada | Hoy › + › Respiración guiada y al tocar el aviso NOT-09 |
| Alarma inteligente (AlarmKit) | Sueño › debajo del planificador: «Me voy a dormir» |
| VO₂ máx. (medido o estimado) | Salud; cintura y cuestionario de actividad en Perfil › Tus datos |
| Resumen matinal e informe semanal de la IA | En Hoy (sustituye a la recomendación) y en Tendencias › Semana pasada; se activan en Perfil › Coach IA |

## 11. Guía de redacción

- Tuteo, frases cortas, verbos de acción («Acuéstate a las 23:10»).
- Números con su referencia («58 ms, +6 sobre tu media»). Si la diferencia no se nota (menos de lo que oscila esa medida sola), «como siempre».
- La cifra y su unidad no se separan al partir la línea («7 h 30 min», «8 km»). En lo que se planea, sin decimales de más: «8 km», no «8,00 km».
- «Algo» delante si una medida se aparta de lo habitual sin salirse de tu rango («respiras algo más rápido»). El rango habitual de una constante es el mismo en todas las pantallas.
- Los días, con su inicial: L M X J V S D (el miércoles, «X»).
- Nunca diagnósticos, alarmismo ni culpa; incertidumbre explicada y, si hace falta, «consulta a un profesional sanitario».
- Términos coherentes con el [glosario](glosario.md).
