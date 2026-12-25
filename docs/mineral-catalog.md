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

Cada mineral puede aparecer en el anillo de su generación y en los dos anillos siguientes, con un máximo en el anillo VI. Se conservan los rangos de cantidad existentes por anillo. Un mineral solo es elegible cuando un especialista de ciencia embarcado ha desbloqueado un nodo de investigación cuya recompensa `resource_discovery` incluye ese mineral. La función de muestreo de sondas consulta directamente el progreso de investigación desbloqueado.\n## Desbloqueo progresivo por investigación\n\nLos 66 minerales se distribuyen en nodos de investigación de Ciencia, manteniendo 11 por generación. La generación I se reparte en tres nodos para conservar los cinco minerales ya desbloqueados por el nodo inicial; las generaciones II–V se fraccionan en cuatro nodos y la VI en cinco. Ningún nodo supera cinco minerales; desde la generación II, el máximo es tres. El Petrolongo conserva su desbloqueo independiente en Ciencia I-1.\n\n| Generación | Nodos de investigación | Minerales por nodo |\n|---|---|---:|\n| I | I-1, I-2, I-3 | 5, 3, 3 |\n| II | II-2, II-3, II-4, II-5 | 3, 3, 3, 2 |\n| III | III-3, III-4, III-5, III-6 | 3, 3, 3, 2 |\n| IV | IV-2, IV-5, IV-8, IV-11 | 3, 3, 3, 2 |\n| V | V-3, V-6, V-9, V-12 | 3, 3, 3, 2 |\n| VI | VI-2, VI-5, VI-8, VI-11, VI-14 | 2, 2, 3, 2, 2 |\n