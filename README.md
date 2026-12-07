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

La migración 20261207152354 revoca privilegios excesivos heredados por defecto y reotorga solo SELECT sobre profiles y SELECT/INSERT sobre ships a authenticated. La migración 20261207152850 limita INSERT sobre ships a las columnas player_id y name; las estadísticas y la clase se asignan mediante valores por defecto en PostgreSQL.

Si PostgREST responde que las tablas no están expuestas, revisa Settings > API / Data API y confirma que public está expuesto. La exposición del esquema en Data API es una configuración separada.

## Configuración de Supabase Auth

Proyecto: https://supabase.com/dashboard/project/vqdjnwqntzvgkibbqsyv

### URL Configuration

En Authentication > URL Configuration configura:

- Site URL (desarrollo): `http://localhost:5173`
- Additional Redirect URLs (desarrollo): `http://localhost:5173/auth/callback`
- Para el modo de ventana, permite también `http://localhost:5173/auth/callback?spaceticaWindow=1` o usa temporalmente `http://localhost:5173/**` solo en desarrollo.
- Cuando exista un dominio de producción, usa ese origen como Site URL y permite las dos rutas de callback exactas en HTTPS.

No uses un comodín amplio en producción.

### Email / Password

En Authentication > Providers > Email:

- Mantén Email habilitado.
- Activa Confirm email para exigir verificación de correo antes de iniciar sesión.
- Configura una longitud mínima de contraseña de 8 caracteres.
- Conserva el enlace de confirmación predeterminado de Supabase o asegúrate de que respeta el RedirectTo enviado por el cliente.

La aplicación envía `emailRedirectTo` a `/auth/callback`. Si el usuario está en la ventana flotante, añade `?spaceticaWindow=1` para volver a la misma ventana tras verificar el correo.

### Google OAuth

Se necesitan credenciales de un OAuth Client ID de tipo Web application. No se deben almacenar en el frontend.

1. En Google Cloud Console, crea un OAuth Client ID de tipo Web application.
2. En Authorized JavaScript origins añade `http://localhost:5173` y el origen HTTPS de producción cuando exista.
3. En Authorized redirect URIs añade exactamente:
   `https://vqdjnwqntzvgkibbqsyv.supabase.co/auth/v1/callback`
4. Copia Client ID y Client Secret en Supabase > Authentication > Providers > Google.
5. Habilita Google y guarda los cambios.
6. Comprueba que las URLs de callback de la aplicación están en la lista de Redirect URLs de Supabase.

El frontend solicita OAuth mediante `signInWithOAuth` y el callback de aplicación `/auth/callback`. La URI que Google debe aceptar es la del servicio Auth de Supabase, no la URL de callback del frontend.

### Límites de configuración

La aplicación está preparada para los flujos anteriores. La activación de Confirm email y Google, la carga de secretos OAuth y la asignación del Site URL son ajustes del panel de Supabase/Google; no se guardan en este repositorio ni se pueden inferir desde el cliente web.

## Flujo implementado

- Registro con email, contraseña y username.
- Confirmación de correo gestionada por Supabase Auth.
- Login con email/contraseña y Google OAuth.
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
- Probar login por email y Google.
- Comprobar que una cuenta nueva va a /create-ship.
- Crear una nave y comprobar IC 100/100, combustible 100/100 y créditos 0.
- Intentar una segunda creación y comprobar que la base de datos la rechaza.
- Verificar que dos usuarios no pueden consultar las naves del otro.
- Comprobar la interfaz en móvil portrait, móvil landscape y escritorio.
- Probar que la ventana emergente conserva el parámetro spaceticaWindow durante OAuth y confirmación de correo.

## Módulos siguientes

Misiones, mercado, agencia de tripulación, economía, combate y Realtime quedan fuera del primer módulo. Realtime se añadirá cuando exista un caso de uso concreto que requiera sincronización en vivo.
