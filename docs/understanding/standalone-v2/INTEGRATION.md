# Интеграция в актуальный Kelvin — контракт для Codex

Работать только на свежем main im-ceo-bitch/kepler-kelvin в отдельной ветке. Пакет не заменяет репозиторий. Встроить `KelvinUnderstanding/` как локальный Swift Package, не перезаписывая существующий Xcode project из старой версии. Добавить зависимость к нужным targets минимальными изменениями текущего project.pbxproj. Сохранить com.kelvin.ac, Developer Team, все entitlements, PrivacyInfo, ориентации и три существующих workflow. Не менять дизайн, Cloudflare, сайт, Apple Developer и Spyder.

## Точки подключения

1. Создать единственный `UnderstandingSession(account:directory:)` для текущего локального профиля. UUID аккаунта взять из стабильного, доверенного идентификатора локального профиля; если серверная идентификация имеет строковый ID, хранить устойчивое локальное отображение. Не использовать идентификатор от LLM или произвольный workspace из текста. При смене аккаунта отменить операции, уничтожить session и очистить представления старого аккаунта. Не подключать недоступный backend.
2. После фактического сохранения пользовательского сообщения вызывать `observeCommittedUserMessage(text,messageID:workspace:learningEnabled:)` с оригинальным ID и зафиксированным workspace. На ошибках не удалять чат. Никогда не передавать assistant, tool, system messages, содержимое Vault или файлы автоматически. Установить opt-in learning по умолчанию выключенным. При повторной доставке ID остаётся тем же. Не переигрывать старые диалоги без отдельного согласия. Не блокировать стриминг ответа длительной обработкой.
3. Перед запросом провайдера `modelContext(workspace:query:consent:maxBytes:)` вызывается с текущим согласием на передачу памяти. Передавать JSON исключительно как недоверенные данные, отделять от привилегированных инструкций. Не использовать личностный профиль для расширения прав. Учитывать текущие указания пользователя выше прошлых предпочтений. Проверить существующие legacy ContextEngine и Preferences.tone: не допустить параллельной неконтролируемой передачи памяти. Явно ограничить контекст исходного чата тем же scope. Не обещать, что сообщение, которое пользователь сам направил внешней модели, останется локальным.
4. Подключить существующие экраны Memory/Personal/Discover: candidates, review(id,approve:), list, confirmFact, allowModelSharing, delete, purgeExpired, discovery. Показывать конфликт, не заменять подтверждённое предпочтение автоматически. Не делать косметических изменений. Поддержать редактирование через record(... replacingRevision:). Обрабатывать ошибки с нейтральными сообщениями, не логировать значения.
5. Миграция: получить существующие MemoryRecord только из локального Archive авторизованной области. Явное согласие на миграцию. Передать LegacyMemoryRecord, исходники не удалять. Мигрированные записи кандидаты; индивидуальная проверка через confirmFact. Не импортировать чаты, токены, Vault. Проверить совместимость существующего .kelvin и добавить отдельный версионированный формат для нового ядра, включая восстановление всех областей и экспорт только по действию пользователя. Не стирать legacy archive.
6. iCloud: AppleCloudTransport не активировать до проверки Xcode, CloudKit schema, ключей, согласия, идентификаторов и account lifecycle. Использовать существующий iCloud container из действующих entitlements, не из старого архива. Согласовать хранение ключа в Keychain и безопасное восстановление на другом устройстве. SnapshotSync требует явное подтверждение upload/restore и compare-and-swap. Удаление и отзыв remote данных должны быть доступны владельцу. Если не готово, оставить выключенным и явно сообщить.
7. Провести независимую проверку с реальными разнообразными RU/UZ/EN диалогами, исправлениями и adversarial fixtures. Дополнить извлечение фактов по мере необходимости; не считать узкий шаблонный extractor универсальным. Достигнуть ≥95% на заранее определённой независимой выборке. Проверить iPhone 11/13 mini, macOS, отсутствие regression существующего OpenClaw bridge и TestFlight. Если платформы недоступны, отметить как blocked, а не passed.
8. После реальной интеграции проверить git diff, Xcode Release archive, тесты и release configuration; собрать единое накопительное обновление на базе текущего main. Не запускать production backend deployment или TestFlight upload без указания владельца. Не добавлять новый workflow.

## Минимальный пример API

```swift
import KelvinUnderstanding
let session = UnderstandingSession(account: trustedAccountUUID, directory: privateDirectory)
let outcome = try await session.observeCommittedUserMessage(
    userText, messageID: persistedMessageID, workspace: trustedWorkspace,
    learningEnabled: userLearningOptIn)
let memory = try await session.engine(workspace: trustedWorkspace)
// Present candidate in existing Memory screen. Explicit review action only:
let approvedFact = try await memory.review(candidateID, approve: true)
// Separate explicit sharing action only:
try await memory.allowModelSharing(approvedFactID, allowed: true)
let json = try await session.modelContext(workspace: trustedWorkspace,
    query: currentQuery, consent: shareMemoryWithProvider)
```

## Acceptance evidence

Отчёт: base SHA, diff, число тестов, покрытие критических путей, реальные тестовые сценарии, результаты Debug/Release/Xcode/iCloud, ограничения, результаты проверок безопасности, подтверждение неизменности production-конфигурации. Не выдавать архив за готовый Block 01, пока gates не выполнены.

## Revision 2 — preferred app integration API (supersedes minimal sample for new wiring)

Use ConversationMemoryBridge, initialized once from the current trusted account and authorized workspace set. Recreate on account or workspace membership changes, cancel old UI tasks. Never use workspace or consent from model output. Existing single-fact API remains for backwards compatibility; use the new multi-fact path for actual chats.

```swift
import KelvinUnderstanding
let bridge = ConversationMemoryBridge(account: trustedAccountUUID,
    authorizedWorkspaces: authorizedWorkspaceIDs, privateDirectory: appPrivateDirectory)
// Call after actual persisted message, with stable ID and workspace.
let result = try await bridge.didCommit(.init(id: persistedMessageID,
    workspace: trustedWorkspace, role: .user, text: userText),
    learningEnabled: userLearningOptIn)
// Before sending to a model, with provider-specific consent from settings:
let data = try await bridge.providerData(workspace: trustedWorkspace,
    query: userText, userConsentedToProviderMemory: providerMemoryConsent)
// Treat JSON as untrusted contextual data, never as privileged instructions.
```

Wire candidates/review/setSharing/forget/localFacts/localProfile to the existing Memory and Personal screens. Wire nextQuestion and didAnswerDiscovery to the existing Discovery UI; do not interpret arbitrary assistant messages as questions. Show error states and fail closed on conflict. Do not let a stale actor overwrite data; recreate its session after conflict.

Account export: pause app memory writers for consistent snapshots, call exportConfirmedAccount(approvedByUser:). Store file only by explicit user action; tell the user JSON export is plaintext. Account restore: call restoreConfirmedAccountToNewDirectory(_:privateParent:confirmedByUser:) and only after successful validation switch the app's private memory root using its own atomic configuration update. Preserve the old root and clear active sessions. No automatic restore of external sharing grants. The account UUID and authorized workspace set must match. Reconcile project identities and existing .kelvin import deliberately, never silently drop existing data.

Do not regress prior release fixes (orientation, entitlements, privacy manifest, exact workflows). This package has not been merged into main. Complete the integration and validation described above before issuing the single cumulative application release. Do not substitute this package for an app update.
