# Product architecture — draft 0.1

Voice and text are equivalent entry points. The proposed navigation is Presence, Conversations, Discover, Activity, Workspaces, Connections and Personal; no tab bar. The current release implements a local skeleton only.

Future runtime: authenticated Kelvin Gateway, session synchronization, model routing, permission enforcement, discovery interview, structured personal context, opportunity evaluation, durable job execution, audit logs. Workspaces must isolate data and authorization on the server, not only in UI. No automatic external actions until explicit scoped consent. Financial writes and payments require human review. Provider integration must use supported authorization and billing. Voice activation uses supported iOS mechanisms; no always-on background microphone workaround.

Development order: (1) foundation/navigation, (2) secure gateway and sessions, (3) voice streaming, (4) adaptive discovery and memory, (5) connections and workspace authorization, (6) durable tasks and audit. This sequence is proposed and can be revised before implementation.
