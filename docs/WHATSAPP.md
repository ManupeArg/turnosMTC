# Conectar WhatsApp (Meta Cloud API)

Con esto la app envía sola los recordatorios y actualiza el turno cuando el paciente toca "Sí, confirmo" o "No puedo ir".

Los nombres de los menús de Meta cambian seguido; si alguno no coincide, buscá el equivalente.

## Antes de empezar: qué número se usa

Un número conectado a la API de esta forma (directo con Meta) **deja de funcionar en la app de WhatsApp o WhatsApp Business del celular**. Por eso hay dos caminos:

- **Número nuevo solo para recordatorios (la opción elegida, y lo que soporta este código tal cual).** Dante sigue atendiendo con su WhatsApp Business de siempre y los recordatorios salen de otro número. Nadie lee lo que los pacientes escriban a ese número: se procesan los botones y, si escriben otra cosa, la app les responde una vez por día con el link al WhatsApp de Dante.
- **El mismo número de Dante ("coexistencia").** Meta lo permite, pero solo dando de alta el número a través de un proveedor autorizado (360dialog, Twilio, etc.), no directo. El resto del código sirve igual; cambia el alta y el envío.

Para probar sin comprometer ningún número, Meta da un **número de prueba** gratis que puede enviar a unos pocos teléfonos que vos autorices. Conviene hacer todo este recorrido primero con ese número.

## 1. Crear la app en Meta

1. Entrá a developers.facebook.com con la cuenta de Facebook que administra el negocio.
2. Creá una app de tipo negocio y agregale el producto **WhatsApp**.
3. Asociala al portfolio comercial (Meta Business) del consultorio; si no existe, se crea en el mismo paso.
4. En WhatsApp > Configuración de la API vas a ver el número de prueba y su **identificador de número de teléfono** (`WHATSAPP_PHONE_NUMBER_ID`). Es un número largo, no el teléfono.
5. Para usar un número real: en esa misma pantalla, "Agregar número de teléfono". Tiene que ser un número que no esté activo en WhatsApp y que pueda recibir un SMS o llamada para verificarlo.

## 2. Crear la plantilla del recordatorio

En WhatsApp Manager > Plantillas de mensajes, creá una con estos datos **exactos**:

| Campo | Valor |
| --- | --- |
| Nombre | `recordatorio_turno` |
| Categoría | Utilidad |
| Idioma | Español (ARG) — código `es_AR` |
| Cuerpo | `Hola {{1}}, te recordamos tu turno en Centro Quiropráctico Santiago el {{2}} a las {{3}} hs. ¿Venís?` |
| Pie (opcional) | `Consultas al WhatsApp del consultorio: 385 518-1934` |
| Botón 1 (respuesta rápida) | `Sí, confirmo` |
| Botón 2 (respuesta rápida) | `No puedo ir` |

Ejemplos que pide Meta para las variables: `Lucía`, `viernes 20/11`, `9:00`.

El orden de los botones importa: el primero confirma y el segundo cancela. Meta revisa la plantilla antes de aprobarla; suele tardar entre minutos y un día.

Si usás otro nombre o idioma, cargá `WHATSAPP_PLANTILLA` y `WHATSAPP_IDIOMA` en Vercel.

## 3. Generar un token permanente

El token que muestra la pantalla de la API vence en 24 horas; sirve para probar, no para producción.

1. En Configuración del negocio > Usuarios > Usuarios del sistema, creá uno con rol de administrador.
2. Asignale la app y la cuenta de WhatsApp Business con control total.
3. Generá un token sin vencimiento con los permisos `whatsapp_business_messaging` y `whatsapp_business_management`. Ese es `WHATSAPP_TOKEN`.

## 4. Variables de entorno en Vercel

En el proyecto de Vercel > Settings > Environment Variables (ninguna lleva `VITE_`, porque no deben llegar al navegador):

| Variable | De dónde sale |
| --- | --- |
| `SUPABASE_SERVICE_ROLE_KEY` | Supabase > Project Settings > API (clave `service_role` o "secret") |
| `WHATSAPP_TOKEN` | Paso 3 |
| `WHATSAPP_PHONE_NUMBER_ID` | Paso 1 |
| `WHATSAPP_APP_SECRET` | App de Meta > Configuración > Básica > Clave secreta de la app |
| `WHATSAPP_VERIFY_TOKEN` | Un texto que inventás vos |
| `CRON_SECRET` | Otro texto largo que inventás vos |

Después de cargarlas, hacé un nuevo deploy para que tomen efecto.

## 5. Conectar el webhook (las respuestas de los pacientes)

En la app de Meta > WhatsApp > Configuración:

1. URL de devolución de llamada: `https://TU-APP.vercel.app/api/whatsapp`
2. Token de verificación: el mismo `WHATSAPP_VERIFY_TOKEN`.
3. Verificá y guardá. Si falla, revisá que el deploy ya tenga las variables.
4. Suscribite al campo **messages**.

## 6. Base de datos y tarea programada

1. En Supabase > SQL Editor, ejecutá `supabase/schema.sql` completo.
2. Abrí `supabase/cron.sql`, reemplazá el dominio y el `CRON_SECRET`, y ejecutalo. Deja una tarea que cada 5 minutos le pide a la app que envíe lo que corresponda.

Si el proyecto gratuito de Supabase se pausa por inactividad, la tarea deja de correr y no sale ningún recordatorio.

## 7. Probar

1. Cargá un paciente con tu propio WhatsApp y un turno para mañana.
2. Forzá una corrida sin esperar los 5 minutos:

   ```bash
   curl -X POST https://TU-APP.vercel.app/api/recordatorios -H "Authorization: Bearer TU_CRON_SECRET"
   ```

   Responde cuántos se enviaron y, si alguno falló, el motivo.
3. Al abrir el turno en la agenda, cada recordatorio muestra "enviado ✓" o el error.
4. Tocá un botón en el mensaje: el turno cambia de estado (la agenda se actualiza sola cada minuto) y recibís un mensaje de confirmación.

## Cómo decide qué enviar

- Se respetan las reglas elegidas en General (Recordatorio 1 y 2).
- No se envía si el paciente ya avisó que no viene, si el turno ya empezó, o si el turno se reservó después del momento en que debía salir ese recordatorio.
- Si ya es hora del segundo recordatorio y el primero no salió, se manda solo el segundo.
- Un envío que falla se reintenta hasta 3 veces, con al menos 10 minutos entre intentos.
- Los pacientes que ya confirmaron también reciben el segundo recordatorio.
- El WhatsApp de consultas (el de Dante) está en `MARCA.whatsapp` de `src/config.ts` y en `CONTACTO` de `servidor/whatsapp.js`; si cambia, hay que cambiar los dos.

## Costos

Meta cobra por cada plantilla entregada y, desde octubre de 2026, también por los mensajes de texto que la app manda como respuesta ("¡Gracias! Tu turno quedó confirmado"). La tarifa depende del país del destinatario: https://developers.facebook.com/documentation/business-messaging/whatsapp/pricing
