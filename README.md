# Spacetica

Módulo inicial de Spacetica: autenticación, creación de la primera nave y dashboard operativo.

## Stack

- Vite 8 + React 18 + TypeScript
- Tailwind CSS 3
- React Router 6
- Lucide React
- Supabase Auth + PostgreSQL + RLS

Se mantiene React 18 y Tailwind 3 por la especificación del proyecto. Las versiones están fijadas en package.json. Requiere Node.js 22.12 o superior.

## Ejecución local

1. Instala Node.js 22.12 o superior.
2. Crea .env.local a partir de .env.example.
3. Completa VITE_SUPABASE_URL y VITE_SUPABASE_PUBLISHABLE_KEY.
4. Instala dependencias con npm install.
5. Inicia el servidor con npm run dev.

Frontend local: http://localhost:5173.

No uses una clave service_role ni una secret key en variables VITE_*. El navegador solo debe recibir una publishable key.

## Presentación vertical / móvil primero

Spacetica utiliza un lienzo de juego de proporción vertical 9:19.5.

- En móviles, el lienzo ocupa el viewport completo.
- En escritorio, el juego aparece centrado dentro de un marco vertical de anchura máxima 430 px.
- El botón «Abrir ventana de juego» abre una ventana emergente independiente de tamaño telefónico. El navegador puede bloquearla; el jugador debe autorizar ventanas emergentes para el sitio.
- En orientación horizontal, el área de juego conserva su proporción vertical y se centra con espacio libre a los lados.
- El manifiesto PWA solicita `portrait-primary` y `standalone`. La preferencia de orientación depende del soporte del navegador y del modo de instalación; no puede imponerse de forma universal en todas las pestañas de navegador.

En móviles compatibles, el jugador puede instalar Spacetica desde el menú del navegador («Añadir a pantalla de inicio» o equivalente) para abrirla como aplicación independiente.

## Base de datos

Las migraciones se encuentran en supabase/migrations/.

Crea profiles, ships, restricciones, índices, políticas RLS, trigger de perfil y RPC create_ship. La RPC es SECURITY INVOKER; la autorización procede de auth.uid(), permisos mínimos y RLS. La restricción UNIQUE de player_id es la garantía definitiva de una nave por usuario, incluso ante solicitudes simultáneas.

Las migraciones aplicadas al proyecto Supabase Spacetica son:

- 20261207152300_initial_auth_and_ships
- 20261207152354_restrict_default_table_privileges
- 20261207152850_limit_ship_insert_columns
- 20261207201453_create_systems_table
- 20261207202004_seed_central_system
- 20261207204008_generate_persistent_universe_systems
- 20261207204209_create_and_seed_planets
- 20261207204327_add_ship_starting_location
- 20261207204511_index_ship_current_location
- 20261207210254_align_ship_coordinates_and_spawn_at_jump_port
- 20261207212918_add_ship_food_resource
- 20261207215209_add_persistent_planetary_travel
- 20261207215320_snapshot_orbital_scale_for_trips
- 20261207215812_fix_orbital_phase_double_precision
- 20261207220100_schedule_server_side_planetary_arrivals
- 20261207222207_set_three_minute_orbital_time_unit_and_travel_speed
- 20261207222429_normalize_orbital_distance_precision
- 20261207225621_set_fuel_consumption_rate
- 20261207230838_add_authoritative_server_clock
- 20261207232745_consume_travel_fuel_gradually_and_allow_route_changes
- 20261207233136_allow_return_routes_from_open_space
- 20261207233256_clear_persisted_space_marker_on_route_start
- 20261208134222_20261208083800_generate_planet_names
- 20261208134604_add_optional_planet_name_suffixes
- 20261208134641_rebalance_optional_planet_name_suffixes

La migración 20261207152354 revoca privilegios excesivos heredados por defecto y reotorga solo SELECT sobre profiles y SELECT/INSERT sobre ships a authenticated. La migración 20261207152850 limita INSERT sobre ships a las columnas player_id y name; las estadísticas y la clase se asignan mediante valores por defecto en PostgreSQL.

Cada planeta tiene un nombre permanente, simpático y extravagante, generado de forma procedural a partir de la semilla del universo y sus coordenadas. Los 13.178 nombres se almacenan en PostgreSQL, son únicos y permanecen estables entre sesiones. La interfaz presenta el nombre en el mapa orbital, la ubicación de la nave, la selección de destino, el tránsito y las zonas locales. El ordinal orbital se conserva únicamente como clave técnica para ordenar las órbitas, relacionar viajes y calcular posiciones; no se muestra como nombre del planeta. Los sufijos son opcionales: aproximadamente el 60 % de los nombres queda sin sufijo, el 25 % recibe una terminación numérica y el 15 % una clave alfanumérica de tres caracteres.

Si PostgREST responde que las tablas no están expuestas, revisa Settings > API / Data API y confirma que public está expuesto. La exposición del esquema en Data API es una configuración separada.


## Viaje orbital

La vista orbital contiene una fila horizontal independiente para cada planeta del sistema. Las filas se apilan verticalmente y cada una conserva una línea de fase de longitud completa. En [A,A,A] se muestran 10 filas; en cualquier otro sistema se muestran exactamente tantas filas como planetas tenga, desde 7 hasta 13. El marcador de cada planeta se desplaza únicamente sobre su propia línea según su fase orbital y vuelve al extremo opuesto al completar la vuelta, mediante un fundido corto. No se colocan todos los planetas en una única pista compartida.

La escala temporal orbital configurada es de 180 segundos por unidad normalizada. Por tanto, el planeta de radio 1 completa una vuelta cada 3 minutos y los demás siguen el periodo de Kepler (180 × radio^1.5 segundos). Los planetas interiores se desplazan más rápido que los exteriores.

La velocidad de referencia de la nave es 1 unidad de distancia normalizada por unidad temporal orbital. Dos planetas consecutivos, con diferencia radial de una unidad y alineados al confirmar, producen un trayecto de 180 segundos. La distancia de otros pares se calcula al iniciar cada tramo, usando la posición de la nave y la posición del planeta de destino en ese momento.

La tasa `fuel_per_distance` es de 5 unidades de combustible por unidad de distancia normalizada. Una separación de una unidad consume 5 unidades en total. **El combustible no se descuenta al despegar**: la base de datos acumula el consumo proporcional a la distancia recorrida y actualiza el saldo fraccionario cada cinco segundos, tanto si el navegador está abierto como si está cerrado. La interfaz muestra el combustible consumido y el saldo que sigue a bordo.

Durante el tránsito, el jugador puede detener la nave en cualquier instante. El servidor contabiliza el combustible hasta el instante de detención, guarda las coordenadas exactas de la nave en el plano orbital y cierra ese tramo como detenido. Al elegir otro destino, la siguiente ruta parte de esas coordenadas —no del planeta de referencia anterior— y cobra únicamente el combustible que se consuma en el nuevo tramo. También se permite regresar al planeta que sirvió como referencia antes de detenerse. Si el combustible se agota, la nave queda detenida en la posición alcanzada, sin teletransportarse al destino.

La llegada, el consumo gradual y la detención se procesan en PostgreSQL mediante la tarea de Supabase Cron cada cinco segundos. El cliente también solicita el procesamiento y actualiza el combustible mientras el vuelo está abierto. El reloj de la interfaz se sincroniza con `get_server_time()` para que el contador use la hora autoritativa de PostgreSQL y no dependa del reloj del dispositivo. Durante cada tramo, el punto de destino queda fijado en la posición orbital calculada para la llegada; no se persigue durante el vuelo.

## Vista de pruebas en GitHub Pages

La rama `feat/auth-and-ship-onboarding` se publica como entorno de pruebas; cada push a esa rama dispara un nuevo despliegue. No se integra `main` ni se marca el proyecto como lanzamiento.

URL prevista: https://lastbostbender.github.io/Spacetica/

Para activar Pages una sola vez:

1. Abre Settings > Pages en el repositorio.
2. En Build and deployment, selecciona **GitHub Actions** como Source.
3. Comprueba en Actions que el flujo **Deploy development preview to GitHub Pages** termina correctamente. La URL también aparece en Settings > Pages.

El proyecto está en un repositorio privado. GitHub Pages permite publicar desde repositorios privados con GitHub Pro o superior; en GitHub Free, el repositorio debe ser público. Aunque el repositorio pueda permanecer privado con un plan compatible, el sitio publicado es público y accesible por internet. No se cambiará la visibilidad del repositorio para activar Pages.

El workflow compila Vite con la ruta base `/Spacetica/` y sirve `404.html` como fallback para las rutas de React Router. El sitio es un entorno de ensayo y no una versión de producción.

## Configuración de Supabase Auth

Proyecto: https://supabase.com/dashboard/project/vqdjnwqntzvgkibbqsyv

### URL Configuration

En Authentication > URL Configuration configura:

- Site URL (desarrollo): `http://localhost:5173`
- Additional Redirect URLs (desarrollo): `http://localhost:5173/auth/callback`
- Callback de GitHub Pages: `https://lastbostbender.github.io/Spacetica/auth/callback`
- Para el modo de ventana, permite también `http://localhost:5173/auth/callback?spaceticaWindow=1` y `https://lastbostbender.github.io/Spacetica/auth/callback?spaceticaWindow=1`.
- Mantén el Site URL de desarrollo en `http://localhost:5173`; ambos callbacks se incluyen en Additional Redirect URLs para que los correos de confirmación regresen al entorno desde el que se registró la cuenta.

No uses un comodín amplio en producción.

### Email / Password

En Authentication > Providers > Email:

- Mantén Email habilitado.
- Activa Confirm email para exigir verificación de correo antes de iniciar sesión.
- Configura una longitud mínima de contraseña de 8 caracteres.
- Conserva el enlace de confirmación predeterminado de Supabase o asegúrate de que respeta el RedirectTo enviado por el cliente.

La aplicación envía `emailRedirectTo` a `/auth/callback`. Si el usuario está en la ventana flotante, añade `?spaceticaWindow=1` para volver a la misma ventana tras verificar el correo.

### Límites de configuración

La aplicación utiliza exclusivamente autenticación mediante correo electrónico y contraseña. La activación de Confirm email y la asignación del Site URL son ajustes del panel de Supabase; no se guardan en este repositorio ni se pueden inferir desde el cliente web.

## Flujo implementado

- Registro con email, contraseña y username.
- Confirmación de correo gestionada por Supabase Auth.
- Login con email y contraseña.
- Callback de autenticación.
- Rutas protegidas /dashboard y /create-ship.
- Creación del perfil por trigger.
- Creación de una nave por usuario mediante RPC.
- Dashboard con integridad del casco, combustible y créditos.

La facción inicial es fundadores. El rol authenticated no tiene permisos de UPDATE ni DELETE sobre profiles o ships. En ships, solo puede insertar player_id y name; la clase y las estadísticas iniciales se asignan mediante defaults de PostgreSQL.

## Comprobaciones antes de integrar a main

- npm run typecheck
- npm run build
- Probar registro y confirmación de correo.
- Probar login y registro mediante email y contraseña.
- Comprobar que una cuenta nueva va a /create-ship.
- Crear una nave y comprobar IC 100/100, combustible 100/100 y créditos 0.
- Intentar una segunda creación y comprobar que la base de datos la rechaza.
- Verificar que dos usuarios no pueden consultar las naves del otro.
- Comprobar la interfaz en móvil portrait, móvil landscape y escritorio.
- Probar que la ventana emergente conserva el parámetro spaceticaWindow durante la confirmación de correo.

## Módulos siguientes

Misiones, mercado, agencia de tripulación, economía, combate y Realtime quedan fuera del primer módulo. Realtime se añadirá cuando exista un caso de uso concreto que requiera sincronización en vivo.
