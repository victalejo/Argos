# Términos de uso de los motores

Revisado el 2026-12-16 a partir de los términos y la documentación oficial de cada proveedor.
**No es asesoría legal**: es lo que dicen los textos, con las citas y enlaces, separado de
nuestra interpretación. Hay que revisarlo antes de cada publicación, porque estos términos
cambian a menudo (varios cambiaron en 2026).

## La premisa de Argos

Argos no toca credenciales: lanza el **binario oficial sin modificar** de cada CLI, en el
servidor del propio usuario y con **la cuenta del propio usuario**. No extrae ni reutiliza
tokens, no hace de proxy hacia las API de los modelos y no comparte cuentas entre personas.
Es una interfaz por encima. Para la mayoría de proveedores esto está documentado como
permitido. Los puntos delicados son dos:
- el **uso continuo** (la oficina, con rondas 24/7);
- **vender** Argos como producto que usa planes de consumidor.

## Por proveedor

### Anthropic · Claude Code

- Los Consumer Terms prohíben el acceso automatizado *«Except when you are accessing our
  Services via an Anthropic API Key or where we otherwise explicitly permit it»*
  ([consumer-terms](https://www.anthropic.com/legal/consumer-terms)).
- La documentación lo permite explícitamente: `claude setup-token` genera un token de
  suscripción para *«CI pipelines, scripts, or other environments where interactive browser
  login isn't available»* ([authentication](https://code.claude.com/docs/en/authentication)).
- La página legal ([legal-and-compliance](https://code.claude.com/docs/en/legal-and-compliance)):
  - prohíbe que terceros *«offer Claude.ai login into their own applications, or … route
    requests through … plan credentials on behalf of their users»*;
  - pero aclara que eso no impide *«an end user from signing in to the unmodified Claude Code
    binary with their own Claude subscription»*;
  - supone *«ordinary, individual usage of Claude Code and the Agent SDK»*.
- Agent SDK: *«Unless previously approved, Anthropic does not allow third party developers to
  offer claude.ai login or rate limits for their products»*
  ([agent-sdk](https://code.claude.com/docs/en/agent-sdk/overview)).

**Interpretación**: Argos encaja en la excepción del binario sin modificar con la cuenta del
propio usuario. Hay dos zonas grises:
- rondas cada 20 minutos 24/7 se alejan de *«ordinary, individual usage»*;
- un Argos vendido podría leerse como «ofrecer los rate limits» del plan.

### OpenAI · Codex

- *«`codex exec` reuses saved CLI authentication by default»*, pero *«API keys are the right
  default for automation»* ([non-interactive](https://learn.chatgpt.com/docs/non-interactive-mode)).
- Con login de ChatGPT en automatización: *«trusted private infrastructure»* y *«only one
  machine or serialized job stream will use a given auth.json copy»*
  ([ci-cd-auth](https://learn.chatgpt.com/docs/auth/ci-cd-auth)).
- Los Terms of Use prohíben extraer salida de forma automatizada y compartir cuenta
  ([terms](https://openai.com/policies/row-terms-of-use/)).

**Interpretación**: con suscripción vale en un servidor privado y **sin ejecuciones en
paralelo con el mismo `auth.json`**. Argos no necesita «Sign in with ChatGPT» porque no toca
tokens.

### Google · Antigravity CLI (antes Gemini CLI)

- Gemini CLI *«was replaced by Antigravity CLI on June 18th, 2026»* para el nivel gratuito y
  Google One ([gemini tos](https://www.geminicli.com/docs/resources/tos-privacy)).
- La FAQ actual de Antigravity (términos revisados hacia el 2-12-2026): *«Running the
  unmodified Antigravity harness through its supported interfaces is permitted»*, incluido el
  modo headless y llamarlo desde otro harness ([faq](https://antigravity.google/docs/faq)).
- Prohibido: usar los tokens OAuth fuera del runtime oficial, usarlo como *«raw model proxy»*
  y *«sharing, pooling, or reselling individual entitlements»*
  ([terms](https://antigravity.google/terms)).
- En el foro hay respuestas contradictorias de antes de la revisión. Una recomienda API key
  para bucles continuos por los errores 429
  ([hilo 186246](https://discuss.ai.google.dev/t/186246)).

### xAI · Grok Build

- *«Use it interactively, headlessly in scripts or bots, or through the Agent Client
  Protocol (ACP) in other apps»* ([overview](https://docs.grok.com/build/overview)).
- API key recomendada para *«Scripts, CI/CD, and headless automation»*
  ([enterprise](https://docs.grok.com/build/enterprise)).
- **Sin verificar**: no se pudieron leer los términos de consumidor (x.ai devolvió 403).

### Meta · Muse Code

- La suscripción solo vale *«through the Muse Code CLI while signed in»*
  ([subscriptions](https://dev.meta.ai/docs/muse-code/subscriptions)).
- *«For scripts and CI, use an API key»* ([auth](https://dev.meta.ai/docs/muse-code/auth)).
- La política de uso prohíbe operar agentes automatizados *«in ways that evade human oversight
  or accountability»* ([AUP](https://dev.meta.ai/legal/acceptable-use-policy)). Argos tiene
  supervisión (Bandeja, actividad, auditoría), lo que ayuda.

### Nous Research · Hermes Agent

- Su proveedor nativo de Anthropic *«routes as Claude Code»* con el plan Max
  ([providers](https://hermesagent.com/docs/integrations/providers)).
  **Interpretación**: choca con la prohibición de Anthropic de enrutar credenciales del plan.
- Los términos de Nous Portal hacen al usuario responsable de cumplir los términos de
  terceros ([terms](https://portal.nousresearch.com/terms)).

### opencode

- Quitó el OAuth de Claude en la v1.3.0 tras peticiones legales de Anthropic
  ([changelog](https://opencode.ai/changelog/v1.3.0.md)). Su opción actual «Claude Agent»
  ejecuta el Claude Code oficial ([providers](https://opencode.ai/docs/providers/)), sin
  aprobación pública de Anthropic: zona gris.
- Con ChatGPT usa «Sign in with ChatGPT», el programa oficial de OpenAI para herramientas
  open source: permitido.

## Consecuencias para el diseño

| Regla (propuesta) | Por qué |
|---|---|
| Cada motor tiene un **modo de autenticación** por servidor: suscripción o API key (en la bóveda) | Elegir lo defendible en cada caso |
| **Puestos de la oficina** (rondas 24/7): API key (decisión del usuario), **salvo los que necesitan `/rc` o conectores** (Coordinación, Recepción · Gmail), que van con la sesión de claude.ai porque Claude Code no admite esas funciones con API key | En todos los proveedores la API key es lo defendible para bucles continuos |
| **Trabajadores** (código): **siempre el CLI con la suscripción del usuario** (decisión del usuario) | Es el uso documentado del binario oficial con tu cuenta |
| Codex con suscripción: **una ejecución a la vez** por `auth.json` (el despachador las pone en cola) | Lo pide la guía de OpenAI |
| Muse Code: su documentación pide **API key** para scripts, lo que choca con «código siempre con suscripción». Queda como motor experimental hasta aclararlo | *«For scripts and CI, use an API key»* |
| Hermes: **nunca** con el proveedor nativo de Claude por suscripción; con claves de API (DeepSeek, OpenRouter…) | Choca con los términos de Anthropic |
| opencode: no ofrecer su login de Claude; con ChatGPT o claves de API, sí | Igual |
| Argos nunca lee, copia ni reenvía tokens de los CLI | Es lo que mantiene a Argos como «interfaz sobre el binario oficial» |
| **Antes de vender Argos**: confirmar con Anthropic (y revisar Google, xAI y Meta) que un producto de pago que lanza su CLI con la cuenta del usuario está permitido | Es la zona gris más importante |

## Pendiente de revisar

- **WhatsApp (WAHA)**: WAHA automatiza WhatsApp Web; no es la API oficial de WhatsApp
  Business. Esta ronda no revisó los términos de WhatsApp. Interpretación: automatizar una
  cuenta personal con un cliente no oficial puede acabar en el **bloqueo del número**, y el
  riesgo crece con los envíos automáticos. Conviene revisarlo antes de activar las respuestas
  automáticas, y valorar la API oficial (WhatsApp Business Platform) para enviar.
- **Gmail por conectores**: lo cubren los términos de claude.ai y de Google para esa
  integración. No se revisó en esta ronda.
