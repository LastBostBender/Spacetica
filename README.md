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

## Base de datos

La migración inicial se encuentra en supabase/migrations/20261207152300_initial_auth_and_ships.sql.

Crea profiles, ships, restricciones, índices, políticas RLS, trigger de perfil y RPC create_ship. La RPC es SECURITY INVOKER; la autorización procede de auth.uid(), permisos mínimos y RLS. La restricción UNIQUE de player_id es la garantía definitiva de una nave por usuario, incluso ante solicitudes simultáneas.

Aplica la migración en el entorno de desarrollo después de verificar que es el proyecto correcto. No ejecutes el SQL sobre producción sin revisar antes el destino y el momento de despliegue.

Si PostgREST responde que las tablas no están expuestas, revisa Settings > API / Data API y confirma que public está expuesto. La migración inicial incluye GRANT explícitos. La migración 20261207152354 restringe privilegios excesivos heredados por defecto y reotorga solo SELECT sobre profiles y SELECT/INSERT sobre ships a authenticated. La migración 20261207152850 limita INSERT sobre ships a las columnas player_id y name; las estadísticas y la clase se asignan mediante valores por defecto en PostgreSQL. La exposición del esquema en Data API es una configuración separada.

## Configuración de Auth

En Supabase > Authentication > URL Configuration:

- Site URL local: http://localhost:5173
- Redirect URL local: http://localhost:5173/auth/callback
- Añade el dominio exacto de producción cuando exista.

Mantén activada la confirmación de correo para registro por email. El enlace debe regresar a /auth/callback.

### Google OAuth

1. En Google Cloud Console, crea un OAuth Client ID tipo Web application.
2. Como URI de redirección autorizada, utiliza el callback que muestra Supabase en Authentication > Providers > Google. El formato es https://<project-ref>.supabase.co/auth/v1/callback.
3. Copia Client ID y Client Secret en el proveedor Google dentro de Supabase.
4. Habilita Google y guarda los cambios.
5. Verifica que http://localhost:5173/auth/callback esté permitido en las URLs de Supabase.

El frontend solicita OAuth con redirectTo apuntando a /auth/callback.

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

## Módulos siguientes

Misiones, mercado, agencia de tripulación, economía, combate y Realtime quedan fuera del primer módulo. Realtime se añadirá cuando exista un caso de uso concreto que requiera sincronización en vivo.
