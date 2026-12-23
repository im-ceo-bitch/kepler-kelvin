# Kelvin Engine 1.0.0 — итоговый кандидат на замену OpenClaw
Дата: 23 декабря 2026. Накопительное обновление для единственного репозитория kepler-kelvin (iOS + macOS + backend). Этапы 01 и 02b входят в ZIP. Не является разрешением на немедленное удаление OpenClaw. Движок работает на Mac, iPhone — клиент; iOS не может выполнять произвольные Mac/CLI операции автономно в фоне.

## Что добавлено
- Версионированный Rust 1.0.0, существующий нативный macOS worker и общий guard single-executor, независимые от OpenClaw.
- Изолированная сборка подписанного macOS приложения; launchd user agents для native worker, двух отдельных Kelvin Connect v2 publishers, двух Telegram ботов и scheduler. Не переиспользует старые процессы; никакого sudo. Watchdog функции заменяются ограниченным launchd restart-on-failure, а не полным точным переносом legacy watchdog.
- Транзакционный журнал переключения, точный fingerprint плана и артефактов, регистрация проверок, контроль обоих cloud claim gates, проверка старых локальных очередей; отказ при неизвестном состоянии.
- Зашифрованный APFS sparsebundle AES-256 с повторным открытием read-only, проверкой содержимого, имён, ссылок и modes. Ditto сохраняет дополнительные метаданные; они не все отдельно проверяются хэшем. Проверка на реальном Mac обязательна. В архив не включаются данные пользователя, токены и Keychain.
- Откат оригинальных launchd loaded/disabled state и plist, перенос только явных legacy каталогов в обратимый карантин после 24 часов и прохождения 20 проверок. Не удаляет глобальные пакеты и общие зависимости, не запускает rm -rf на данных пользователя.
- Идемпотентный офлайн импорт отобранных markdown и строго типизированных расписаний; новые расписания выключены. Никакого автоматического переноса AGENTS.md, prompt-injection, сырых историй или ключей.

## 1. Сборка и инвентаризация без переключения
Поместить ZIP в корень существующего репозитория и применить привычным ZIP-updater. CI и wrangler.toml не меняются. Для сборки на Mac нужны Xcode, Cargo, Python 3.10+, подходящая Apple signing identity. Для Intel и Apple Silicon сборка нативная на соответствующем устройстве.
```sh
bash Kelvin/EngineRust/scripts/build-release.sh
python3 -B Kelvin/EngineRust/scripts/migration-preflight.py --output "$HOME/kelvin-final-inventory.json"
```
Сборка не публикует, не меняет старый launchd, не переключает backend. Если версия уже поставлена, не перезаписывать. Если одна из двух независимых установок (app/engine) завершилась лишь частично, сверить артефакт и завершить после ревью; не удалять состояние. Rust/Swift/Apple signing должны реально пройти на Mac; Cargo.lock требуется сохранить после успешного разрешения зависимостей. 
Подготовить отдельный тестовый backend и применить ADDITIVE migrations 0012 и 0013 после 0011. Флаги из этапа 02b сначала включать на review; производственная БД не меняется этим ZIP. Подтвердить native backend admission/drain отдельно от двух Kelvin Connect publishers. Не запускать два обработчика с одним устройством, ботом или профилем.
 
## 2. Частная конфигурация 
В каталоге ~/Library/Application Support/Kelvin/Migration/release-1.0.0 создать приватный manifest.json (0600; каталог 0700). Все пути абсолютные реальные, не symlink; рабочие каталоги отдельные 0700. Скопировать operator-config.example.json и локально заполнить для каждого нужного operator root; не коммитить. Пример схемы ниже: заменить все placeholders реальными локальными путями. Реальные имена старых служб берутся из preflight, не из примера. Никакие credentials не отправлять в чат.
```json
{
  "app": "/Users/OWNER/Library/Application Support/Kelvin/Releases/1.0.0/KelvinMac.app",
  "engine": "/Users/OWNER/Library/Application Support/Kelvin/Engine/1.0.0/bin",
  "python": "/ABSOLUTE/REAL/PYTHON3",
  "publishers": {
    "primary": {"config": "/PRIVATE/PRIMARY/device.json", "publisher": "kelvin-connect", "root": "/Users/OWNER/kelvin-v1-primary"},
    "secondary": {"config": "/PRIVATE/SECONDARY/device.json", "publisher": "kelvin-connect-secondary", "root": "/Users/OWNER/kelvin-v1-secondary"}
  },
  "bots": {"primary":{"root":"/Users/OWNER/kelvin-v1-bot1"},"secondary":{"root":"/Users/OWNER/kelvin-v1-bot2"}},
  "scheduler": "/Users/OWNER/kelvin-v1-schedule",
  "legacy_services": {
    "ai.kelvin.watchdog":"retire",
    "ai.kelvin.connect":"retire",
    "ai.kelvin.remote-fallback":"retire",
    "ai.openclaw.gateway":"retire",
    "ai.kelvin.connect.secondary":"retire",
    "ai.salesengine.runtime":"keep",
    "ai.salesengine.scheduler":"keep"
  },
  "legacy_roots": {
    "openclaw":"/Users/OWNER/.openclaw",
    "connect-primary":"/Users/OWNER/.local/share/kelvin-connect",
    "connect-secondary":"/Users/OWNER/.local/share/kelvin-connect-secondary"
  }
}
```
Указать только реально обнаруженные каталоги и службы. Keep SalesEngine — исключительно после подтверждения независимости от OpenClaw; если зависимость есть, создать/проверить независимый entrypoint до cutover. Для legacy publisher точное поле publisher и origin/site из установленного device config; device ID/key, service bearer остаются приватно. Origin разных publishers должен отличаться. Owner API вызывается только через реальную авторизацию Sites; если сервисный credential не имеет owner-level permissions, CLI должен отказать. Не подделывать заголовок владельца, не пытаться обойти отказ. В таком случае нужен корректный поддерживаемый owner access и повторная проверка, а не ручное редактирование journal. 
Два Telegram config: aliases primary/secondary, разные bot_id; токены только из 0600 файлов вне legacy; getMe/getWebhookInfo на этапе activate. Настроить локальные CLI подписки Codex/Claude, TCC screen/AX и MCP в точных локальных allowlists (см. 02b). Оплата API Gemini по умолчанию выключена. Для Mac LaunchAgent нужен авторизованный пользовательский GUI session, экран/системные разрешения macOS и доступ к ранее выданному Keychain. Сон выключенного Mac не равнозначен работающему серверу.
 
## 3. Команды переключения — запускать только локально после подтверждения
```sh
ROOT="$HOME/Library/Application Support/Kelvin/Migration/release-1.0.0"
BIN="$HOME/Library/Application Support/Kelvin/Engine/1.0.0/bin"
python3 -B "$BIN/migration/kelvin_cutover.py" --root "$ROOT" prepare "$ROOT/manifest.json"
python3 -B "$BIN/migration/kelvin_cutover.py" --root "$ROOT" status
```
Сохранить выданный plan_digest в переменную PLAN. Каждое изменение требует точного digest. 
```sh
ctl() { python3 -B "$BIN/migration/kelvin_cutover.py" --root "$ROOT" --confirm "$PLAN" "$@"; }
ctl record pre "$ROOT/pre-evidence.json"
ctl pause
ctl quiesce
ctl backup
ctl activate
ctl record live "$ROOT/live-evidence.json"
ctl resume
```
- **prepare:** фиксирует точный release, подписанное приложение, сервисы и их original state, два провайдера и шесть новых launch agents. Не останавливает legacy.
- **record pre:** вручную проверенные результаты до cutover: signed_build, isolated_workflows, inventory_complete, credentials_enrolled, legacy_local_idle, exclusive_telegram, native_backend_ready, rollback_rehearsal. Native backend в том числе отдельное ручное доказательство отсутствия незавершённых облачных слотов. 
- **pause:** фиксирует исходное состояние двух gates; при outstanding/queued/unconfirmed/permit ждать завершения или вернуться к плану. Не отменяет задачи. Если очередь не может опустеть при pause, вернуть исходное состояние через согласованное восстановление владельцем, обработать queued задачи, повторить с новым планом.
- **quiesce:** закрыть старый foreground Kelvin; native drain marker, проверка блокировки и локальных журналов, отключение и перемещение выбранных plist. Не меняет системные LaunchDaemons. Не может доказать любой неизвестный кастомный процесс; preflight + ручная проверка обязательны.
- **backup:** остановленные legacy данные шифруются локально; пароль вводится в Терминал (не в argv). Если mount/readback/диск не проходят, не продолжать. Скопировать проверенный encrypted sparsebundle на независимый приватный носитель и выполнить учебный restore-copy. 
- **activate:** повторно проверяет snapshot и подпись, удостоверяется в точных Telegram identity без polling; запускает native и gateways на закрытых gates. Native backend должен быть отдельно безопасно подготовлен, т.к. другой канал. В течение review убедиться, что обе gateway heartbeat имеют текущий version marker, свежий poll, правильный route и native worker работает.
- **record live:** fresh_heartbeats, native_worker_ready, telegram_identity, no_legacy_executor. Это локальные attestations с хэшем фактических свидетельств, не автоматические сертификаты. 
- **resume:** включает новые Telegram и scheduler; возвращает исходное состояние cloud gates. Если gate изначально был paused, остаётся paused. При частичной ошибке пытается закрыть оба gates; проверить реальное состояние, автоматического обещания успеха нет.
- **rollback:** на любом частичном переключении (после pause) сначала закрывает оба gates, ждёт завершения work и доставки receipts, останавливает новые сервисы только после локального drain. Возвращает только исходные plist/каталоги без overwrite; сохраняет новые журналы. При queued/uncertain — вручную урегулировать, не чистить SQLite. Команда может потребовать повторного запуска после ожидания. При отсутствии owner auth или конфликте она должна остановиться. Если резервная копия требуется для ручного восстановления, `ctl restore-copy openclaw "$ROOT/restores/openclaw-copy"` создаёт отдельную копию, не переписывает живые данные.
 
## 4. Очевидные требования к фактическим доказательствам
Формат private evidence JSON (для pre, live или post — только соответствующие ключи; пример НЕ является готовым доказательством):
```json
{"plan_digest":"REPLACE_WITH_ACTUAL_DIGEST","checks":{"signed_build":{"result":"pass","observed_at":0,"evidence_sha256":"REPLACE_WITH_ACTUAL_64_HEX_SHA256","note":"Describe the actually observed local test and result"}}}
```
Время Unix seconds, хэш реально сохранённого локального протокола/скриншота/лога; не записывать пароли. Никакие шаблонные результаты не pre-approved. Проверка CLI связывает attestations с планом и временем, но не распознаёт истинность скриншота или стороннего результата. Все post проверки должны быть выполнены после activation.

| Проверка | Что реально проверить на Mac перед retirement |
|---|---|
| durable_tasks | перезапуск во время тестовой задачи; no duplicate; ACK & receipt |
| codex_subscription | реальный авторизованный локальный CLI без API key fallback |
| claude_subscription | реальный авторизованный CLI и переключение |
| gemini_fallback | реально используемый авторизованный fallback, отдельно согласовать API стоимость; сейчас нет полной автоматической замены |
| agent_routing | пять исходных ролей, доступы, результаты и маршрутизация |
| browser_profiles | все используемые профили и авторизованные сессии; не переносить cookies |
| native_mac_control | screen/AX/TCC, окна, ввод и реальные device permissions |
| file_project_tools | чтение и проверенный patch/commit с точной областью |
| github_cloudflare | тестовый репозиторий/preview deploy без нарушения CI |
| xcode_simulator | сборка iOS/macOS, запуск симулятора, UI и ошибки |
| telegram_chatplace | два бота; фактический ChatPlace список tools, разрешения и нужные сценарии |
| mcp_skills_plugins | каждый фактически используемый skill/plugin, schema/auth и результат; кастомный код требует отдельного переноса |
| schedule_watchdog | перезапуск launchd, календарь, review pending и расписания с timezone |
| memory_history | выбранные данные, поиск, восстановление и согласованные границы history; generative dreaming не реализован полностью |
| sales_agents | продажи/Sellbird/SalesEngine: фактический сценарий; оставить независимые сервисы если нужно |
| legacy_connect | оба publish endpoints, безопасный v2 claim/result/confirm |
| background_worker | UI закрыт, нативный worker не завершается ошибкой Keychain, launchd restart |
| backup_restore | сбор и реальное открытие encrypted image, rehearsal восстановления |
| sleep_reconnect | сон/пробуждение Mac, повторное подключение, отсутствие дублей |
| single_executor | отсутствие старого executor, gate/локальные locks и отсутствие параллельного polling |

До окончания проверки держать legacy удалённым из активного launchd, но сохранённым; rollback доступен. После как минимум 24 часов наблюдения выполнить `ctl record post "$ROOT/post-evidence.json"` и `ctl retire`. Это обратимый карантин старого экземпляра, НЕ окончательное физическое удаление. Реальное удаление пакета OpenClaw и его оставшихся конфигураций требует отдельной сверки менеджера установки, зависимостей и подтверждения пользователя после периода наблюдения. Не удалять Node/Python, Keychain, shared npm packages, repo/caches indiscriminately.

## 5. Импорт памяти и расписаний
Создать отдельный local import manifest с полями memory (array of {agent, source, sha256}) и schedules (array of {id, agent, plan, rule}). Допустимые планы и правила см. 02b. Выбрать ровно очищенные private Markdown и local typed schedules. Использовать отдельный target operator root, например scheduler или native owner root. 
```sh
python3 -B "$BIN/migration/kelvin_import.py" --root "$TARGET" --manifest "$PRIVATE_IMPORT"
python3 -B "$BIN/migration/kelvin_import.py" --root "$TARGET" --manifest "$PRIVATE_IMPORT" --confirm "$IMPORT_DIGEST"
python3 -B "$BIN/operator/kelvin_local.py" --root "$TARGET" schedule-review "$SCHEDULE_ID"
python3 -B "$BIN/operator/kelvin_local.py" --root "$TARGET" schedule-enable-reviewed "$SCHEDULE_ID" "$SCHEDULE_DIGEST"
```
Import is replay-safe for equal entries; conflicting entries never overwrite. Newly enabled schedules submit pending local approval jobs, not arbitrary unattended operations. Memory is deterministic local storage, not automatic model context and not a complete import of OpenClaw conversation history. 

## Verification and known limitations
- 62 backend tests, 22 migration/native source contract tests, 16 executable Python operator/transport tests, 15 executable migration tests passed in Linux. Migration tests use synthetic wire/launchd/image operations: NOT proof that actual launchctl, hdiutil, codesign or publisher authorization succeeded.
- Rust and Swift compiler absent in current environment; actual signed native build and TestFlight not run. Cargo dependency lock is not yet produced by this environment.
- Last live Kelvin Connect response: MAC_OFFLINE; no launchd change, gate pause, deployment, external account call or deletion performed. Read-only drain response from one publisher was not a global drain certificate.
- Unresolved proven parity: custom user skills, exact model authorization/fallback, ChatPlace, SalesEngine/Sellbird, old memory/history/dreaming, external automations, both live publishers, native Keychain/TCC and actual end-to-end iOS client. Further real-configuration work may be required after the audit. Candidate must not be represented as 100% production verified or full replacement before actual acceptance.
