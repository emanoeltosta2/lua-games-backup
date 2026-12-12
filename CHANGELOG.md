# Changelog

## 1.4.0

- Keep the Google Drive bridge available when the configured loopback port is already occupied by another process.
- Select an available local port and write it to the bridge session before serving OAuth or status requests.

## 1.3.11

- Recover when the local bridge request throws instead of returning an HTTP error, including stale session cleanup and relaunch.
- Report process launch errors and avoid throttling failed launch attempts for 45 seconds.
- Bound the Google login request so Steam's backend can return a useful result instead of timing out.

## 1.3.10

- Keep cloud status checks local and bounded; a stopped bridge no longer makes the panel report a missing OAuth Client ID.
- Keep Google login available when the bridge status is unknown, and avoid launching/retrying the bridge from status and startup checks.
- Make cloud backup and restore available when the connection state cannot be verified.

## 1.3.9

- Bound Google bridge status and login calls so an unavailable local service cannot block all backend RPCs for 60 seconds.
- Keep the longer timeout for cloud backup and restore operations.

## 1.3.8

- Recover automatically when the Google Drive bridge exits and leaves a stale session file.
- Keep the Google OAuth login available when the bridge is restarting, as long as the bundled client configuration is valid.

## 1.3.7

- Mark the Google Drive bridge as a Windows GUI application so launching it does not open a command window.
- Keep the detached startup through Millennium's process helper.

## 1.3.6

- Replace direct Win32 FFI process launch with Millennium's supported `utils.exec` API to prevent Lua VM access violations.
- Keep the Google Drive bridge detached while it starts.

## 1.3.5

- Defer the automatic Google Drive check until the Steam interface has rendered.
- Avoid launching duplicate bridge processes during overlapping startup requests.
- Call the Millennium backend through the module-scoped frontend helper.

## 1.3.2

- Simplifies the README for end users.

## 1.3.1

- Translates the installation and usage guide to English.

## 1.3.0

- Move o Client Secret OAuth para um intermediário privado no Google Apps Script.
- Mantém o Client ID e a configuração distribuível sem segredo no pacote público.
- Valida a troca real de login Google pelo intermediário antes de salvar o token local.

## 1.2.0

- Adiciona login integrado com o Google Drive usando OAuth 2.0 e PKCE.
- Sincroniza uma vez por inicialização da Steam e permite envio manual.
- Mantém somente o backup mais recente, apagando a versão anterior apenas após
  a publicação completa da nova versão.
- Preserva o backup da nuvem quando uma instalação nova não contém jogos Lua.
- Inclui somente manifestos referenciados por `setManifestid(...)`.
- Restaura sem sobrescrever arquivos locais existentes.
