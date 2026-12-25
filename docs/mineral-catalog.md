# Catálogo de minerales

Spacetica define 66 minerales brutos de ciencia distribuidos en seis generaciones. Cada generación contiene exactamente:

- 6 minerales comunes
- 4 minerales raros
- 1 mineral épico

La rareza clasifica la frecuencia de prospección; no representa calidad, precio ni valor de fabricación.

## Pesos relativos de las sondas

El sorteo ponderado de recursos utiliza estos pesos relativos:

| Rareza | Peso de selección |
|---|---:|
| Común | 50 |
| Raro | 15 |
| Épico | 5 |

Estos pesos solo afectan la selección del recurso después de que el ciclo de una sonda ya superó su comprobación de probabilidad de hallazgo. No modifican la probabilidad general de encontrar algo, el intervalo de muestreo, el rango de cantidades, la capacidad de carga ni la vida útil de la sonda.

## Catálogo

Todos los nombres visibles siguen la convención en minúsculas «mineral de [nombre]». La materia prima de cobrelita sustituye al nombre anterior «mineral de cobre»; el código técnico `copper_ore` se conserva para no romper referencias existentes.

| Generación | Comunes (6) | Raros (4) | Épico (1) |
|---|---|---|---|
| I | mineral de cobrelita, mineral de chatarix, mineral de ferrumbio, mineral de nicotril, mineral de cobaltrón, mineral de plomurio | mineral de vanadisco, mineral de titanurio, mineral de osmelita, mineral de iridón | mineral de xenocristal |
| II | mineral de ñorbio, mineral de tragoluz, mineral de brumario, mineral de grafenio, mineral de silicónix, mineral de ferraluz | mineral de paladrito, mineral de rodonio, mineral de luminita, mineral de vortelita | mineral de cronocuarzo |
| III | mineral de escarchón, mineral de fulgorcio, mineral de heliodrón, mineral de plasmurio, mineral de carbonio, mineral de cuarzón | mineral de neodimio, mineral de vantrax, mineral de prismalio, mineral de densitio | mineral de taquionita |
| IV | mineral de sombrerio, mineral de pedorio, mineral de zumbalita, mineral de chisporón, mineral de volframio, mineral de cinetita | mineral de obsidrón, mineral de gravital, mineral de arcanita, mineral de umbrelio | mineral de singularita |
| V | mineral de solomio, mineral de mordeluz, mineral de revoltio, mineral de tardalio, mineral de ferrolux, mineral de silvetrio | mineral de quasarita, mineral de nucleón, mineral de isotoprax, mineral de magnetrilo | mineral de estelario |
| VI | mineral de pompurio, mineral de raróxido, mineral de estropicio, mineral de mugrélula, mineral de ñambrio, mineral de hiperón | mineral de vacuolita, mineral de exoterrio, mineral de planckita, mineral de gravitón | mineral de omniferrita |

Todos los minerales siguen siendo materiales brutos sólidos de ciencia medidos en kilogramos. La densidad base, el volumen de carga y el precio de referencia permanecen uniformes; la rareza por sí sola no implica ventaja económica ni de fabricación.

## Elegibilidad por anillo e investigación

Cada mineral puede aparecer en el anillo de su generación y en los dos anillos siguientes, con un máximo en el anillo VI. Se conservan los rangos de cantidad existentes por anillo. Un mineral solo es elegible cuando un especialista de ciencia embarcado ha desbloqueado un nodo de investigación cuya recompensa `resource_discovery` incluye ese mineral. La función de muestreo de sondas consulta directamente el progreso de investigación desbloqueado.

## Distribución de descubrimientos por investigación

Los 66 minerales se distribuyen entre los 56 nodos de Ciencia. Cada nodo desbloquea al menos un mineral y cada mineral aparece exactamente una vez. La distribución por generación indica cuántos minerales se desbloquean en los nodos de ese rango; puede incluir minerales de generaciones anteriores para completar los nodos avanzados.

| Generación | Nodos | Minerales desbloqueados | Cantidad por nodo |
|---|---:|---:|---|
| I | 3 | 10 | 5, 2, 3 |
| II | 5 | 7 | 1, 1, 1, 2, 2 |
| III | 7 | 7 | 1 en cada nodo |
| IV | 11 | 12 | 1, 1, 1, 1, 1, 2, 1, 1, 1, 1, 1 |
| V | 13 | 13 | 1 en cada nodo |
| VI | 17 | 17 | 1 en cada nodo |
| **Total** | **56** | **66** | |

La distribución conserva los cinco minerales comunes ya desbloqueados en Ciencia I-1 y el descubrimiento de Petrolongo en ese mismo nodo. Los cinco minerales raros/épicos de cada generación se mantienen en sus nodos finales: I-2–I-3, II-3–II-5, III-3–III-7, IV-7–IV-11, V-9–V-13 y VI-13–VI-17.

Para poblar todos los nodos sin duplicar minerales, algunos comunes se desbloquean en rangos posteriores a su generación: chatarix y escarchón en IV-6; grafenio y tragoluz en V-7–V-8; norbio y silicónix en VI-7–VI-8; fulgorcio, heliodrón y plasmurio en VI-9–VI-11; y zumbalita en VI-12. La generación del mineral sigue determinando su disponibilidad geológica, no el rango de investigación que lo desbloquea.

## Elegibilidad por anillo y función de prospección

Cada mineral puede aparecer en el anillo de su generación y en los dos anillos siguientes, hasta el anillo VI. Los perfiles de selección ponderada y los rangos de cantidad permanecen sin cambios. La investigación desbloqueada filtra qué recursos puede seleccionar la sonda; después, el perfil del anillo determina el sorteo y la cantidad. La distribución de investigación no altera la probabilidad general de hallazgo ni los perfiles geológicos.
