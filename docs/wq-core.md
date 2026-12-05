# WQ core in Fish Pocket

This fork keeps Fish Pocket as the host app and adds the WQ-Coucou core as a
fifth tab, **WQ**. The tab is the WQ chat, not a link to the old app.

## What is included

- Chat sessions, drafts, attachments, edit/regenerate/revert and model-written
  context compaction.
- Independent provider profiles (OpenAI-compatible, Anthropic, custom
  endpoints), per-provider model lists, Keychain API keys and per-model
  reasoning effort detection.
- External MCP servers over HTTP/SSE with per-server tools. There is no local
  MCP bridge in the app.
- Tool calling through the provider protocols: OpenAI `tool_calls`/`role: tool`
  and Anthropic `tool_use`/`tool_result`.
- On-device PoC/CVE search and download, local device audit, JavaScript skills
  and the WQ container/probe tools.
- IBM Plex UI, warm dark/sand light colors and the orange accent.

WQ data is separate from Fish Pocket's engine data:

- Sessions and attachment metadata: `Application Support/WQCoucou/sessions.json`
- Attachment bodies: `Application Support/WQCoucou/Attachments/`
- Provider profiles and MCP configuration: `UserDefaults` (`wq.*`)
- API keys and MCP tokens: iOS Keychain

## Build and test

The WQ lane is `.github/workflows/wq-build.yml`. It runs on `macos-26` with
the newest Xcode 26 image, executes Fish Pocket's Swift rule tests and the
`WQTests` unit tests, then archives and packages an unsigned IPA. The archive
step is skipped when any test fails.

The test target is `app/WQTests`, generated from `app/project.yml`. The WQ
sources are in `app/DshIOS/WQ`, and the fonts/CVE seed are in
`app/WQResources`.

## Platform notes

- The app still supports iOS 17. WQ uses `BGContinuedProcessingTask` only on
  iOS 26; on older systems a short background assertion is the honest limit.
- WQ does not require Face ID. The local audit only checks whether
  device-owner authentication is available and never presents a biometric
  prompt.
- The container bridge uses private ContainerManager symbols and is intended
  for sideloaded research builds, not App Store distribution. It reports
  `unsupported` when the symbols or entitlements are unavailable.
- WQ's direct `open`/`statfs`/`symlink` calls bypass Fish Pocket's DshRoot
  path virtualization so they operate on the real container tree.