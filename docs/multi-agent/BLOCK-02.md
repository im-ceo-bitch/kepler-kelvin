# Kelvin Multi-Agent — Block 02 · Agent Management

Накопительное обновление Block 01 + Block 02 для `kepler-kelvin-main 6.zip`. Новые файлы — `manage.py`, `test_manage.py`, этот документ и отчёт `CHECKS-02.txt`; обновлён только интеграционный SKILL.md. Вложенный OpenMausBot 0.1.191 и весь код Block 01 сохранены, исходный upstream engine не переписан. Никакого нового планировщика, модели, драйвера, хранилища или движка чатов. UI, iOS, Xcode, backend и текущий OpenClaw Gateway не изменены. Установка пакета GitHub не запускает runtime автоматически.

## Границы архитектуры

`team.py` — только оригинальная External Runtime capability (peers, delegate, assignment) и запуск локального OSS. `manage.py` — отдельная административная консоль владельца, фиксированные маршруты upstream, JSON-ответы. Она не доступна через MCP или Telegram и не должна запускаться агентами. Управляющий Kelvin получает результаты через Block 01; специалисты исполняются нативными драйверами OpenMausBot, а не повторно в OpenClaw. Групповые комнаты используют оригинальный OpenMausBot routing, отдельные прямые чаты и история — его же SQLite. Общая модель/память Kelvin не изменяются. Секрет владельца не передаётся в skills. OAuth использует оригинальный провайдерский flow; не копируем сессии из OpenClaw и не обходим ограничения провайдеров. Отдельный доступ/подписка может понадобиться.

**Важное ограничение:** upstream external-runtime не имеет API записи от лица внешнего Kelvin в групповой чат и создания агентов. Поэтому комнаты состоят из специалистов, Kelvin делегирует извне и может подготовить JSON-предложение о создании нового агента, которое утверждает владелец. Не запускаем второй автономный Kelvin на модели внутри OpenMausBot. Полноценный единый групповой чат с внешним Kelvin как видимым автором, стриминг и управление с iPhone относятся к следующей интеграции интерфейса, и требуют отдельной проверки поддерживаемого API/моста. Не выдавать их за реализованные здесь. Не подключены реальные Instagram/Cloudflare/GitHub инструменты; специализация и skill — не автоматически выданные права доступа. Нет OS sandbox между процессами одного UID; токены могут быть доступны другим процессам пользователя. Не давать произвольный shell или Full access, не хранить секреты в памяти/промптах, не подключать непроверенные навыки и не давать реальные чувствительные операции до проверки. При необходимости отдельного безопасного исполнения использовать отдельный OS account/изолированную среду. У upstream safety floor и Ask есть ограничения по драйверам.

## 1. Развёртывание

Из корня актуального checkout после применения накопительного ZIP. Если Block 01 не установлен на Mac, выполните инструкции `BLOCK-01.md`. Не устанавливайте поверх существующего runtime; если он уже установлен и готов, переустановка OpenMausBot не нужна. Административную консоль запускайте из checkout (импортирует неизменённый `team.py` рядом и обращается к уже установленному runtime). Для всех команд ниже:

```sh
M="Kelvin/MacRuntime/MultiAgent/manage.py"
R="$HOME/Library/Application Support/Kelvin/MultiAgent/team.py"
python3 "$R" status
python3 "$M" --help
```

Если нет owner-session, остановите именно MultiAgent service/foreground runtime (см. Block 01), затем запустите `python3 "$R" serve --pair-owner`, дождитесь readiness, оставьте терминал открытым. В другом терминале выполняйте команды. Если сессия уже есть, не создавайте новую. При отказе из-за срока действия — отозвать/проверить старую сессию по процедуре Block 01 и повторно пройти pairing, не удалять состояние вслепую. Админ-CLI проверяет PID, OSS edition, owner session ID, admin+client scopes и expiresAt. HTTP только 127.0.0.1. Результаты операций могут содержать персональные данные, не публикуйте логи. `--confirm` требуется для всех записей, никаких автоматических ретраев. Если POST мог быть принят, сначала проверьте реальное состояние. Блокировка сериализует только этот локальный CLI, не все возможные upstream клиенты.

## 2. Провайдеры и выбор конкретной модели

```sh
python3 "$M" models
python3 "$M" auth-start INSTANCE_ID --confirm
python3 "$M" auth-status INSTANCE_ID FLOW_ID
# только если сам оригинальный провайдер требует pasted-code:
python3 "$M" auth-complete INSTANCE_ID FLOW_ID --confirm
# отмена, если необходимо:
python3 "$M" auth-cancel INSTANCE_ID FLOW_ID --confirm
```

Выполнять на компьютере с OpenMausBot. Открывайте только официальный адрес провайдера в возвращённом flow; одноразовые коды не передавайте в чаты. При необходимости установить CLI провайдера официальным способом и обновить список моделей. Код вводится скрыто; токены владельца не печатаются. Поля OAuth authorizationUrl/userCode намеренно доступны владельцу в терминале и являются чувствительными. Список моделей зависит от реальных доступных драйверов; не считать примеры ниже фактическими ID. Перед созданием или сменой модели проверяется `snapshot.state`, явный `authenticated:false`, каталог instanceId/model, затем оригинальный `requireAvailableModel:true`. Никакого автоматического fallback в интеграционном слое. Оригинальный драйвер может самостоятельно применять свои провайдерские правила/ограничения — их проверка на Mac остаётся обязательной. Поддерживаются уже зарегистрированные экземпляры; добавление нестандартных провайдеров и независимых OAuth аккаунтов выполняется штатными средствами upstream, не реализовано повторно.

## 3. Kelvin и специалисты

```sh
python3 "$M" roster
# В свежем upstream обычно уже есть Chief of Staff. Выберите его активный thread.
python3 "$M" manager-bind CHIEF_ID THREAD_ID --confirm
# manager-create только если в roster действительно нет существующего Chief:
python3 "$M" manager-create INSTANCE_ID MODEL_ID --confirm
# после создания привязать возвращённые bot ID и active thread ID
python3 "$R" peers
```

`manager-bind` проверяет idle, отсутствие других привязок, комнат и дубликата имени; назначает существующему Chief имя Kelvin и безопасные настройки, затем использует оригинальный Block 01 bind. Это явное изменение **профиля выбранного upstream-бота** (не профиля Kelvin/OpenClaw). Не выбирайте уже работающего сотрудника: сначала сохраните его инструкции. Если операция частично прошла, проверьте roster, повторно не создавайте бота. Внешняя привязка не является OS-запретом запуска через сторонние клиенты; не запускайте native Chief самостоятельно. Новая консоль блокирует отправку сообщений внешнему управляющему и его добавление в комнаты. Исходный OpenClaw skill сохраняет ограниченную capability.

```sh
printf '%s' 'Пиши код, проверяй тесты, не деплой без разрешения.' | python3 "$M" create Developer 'Software Engineer' CLAUDE_INSTANCE CLAUDE_MODEL --confirm
printf '%s' 'Изучай публичные источники, указывай доказательства.' | python3 "$M" create Research 'Market Researcher' GEMINI_INSTANCE GEMINI_MODEL --confirm
printf '%s' 'Готовь контент-планы и черновики, не публикуй.' | python3 "$M" create Instagram 'SMM' GPT_INSTANCE GPT_MODEL --confirm
python3 "$M" roster
python3 "$M" model BOT_ID INSTANCE_ID MODEL_ID --confirm
printf '%s' 'Новые постоянные инструкции' | python3 "$M" profile BOT_ID 'New role' --confirm
python3 "$M" archive BOT_ID --confirm
python3 "$M" restore BOT_ID --confirm
```

Замените плейсхолдеры результатами `models`, `roster`. Имена уникальны в пределах этого адаптера, обычные агенты получают Ask, computer Off, browser Off, no auto allow, no external MCP server list, helper off. Создание не отправляет тестовый запрос модели. Оригинальный upstream может сохранять индивидуальные overrides старых чатов; `model` меняет bot default и выбранную переписку по upstream contract. Для старого чата с другим modelSelection явная команда `thread-model BOT THREAD INSTANCE MODEL --confirm` восстанавливает модель сотрудника; прямой send откажется при расхождении. Это не гарантия, что все upstream клиенты/групповой runtime соблюдают такую же политику; проверить фактические модели в реальных E2E.

Kelvin может выдать предложение в виде JSON (`name`, `title`, `instanceId`, `model`, `instructions`). Сохраните его как обычный локальный файл, затем `python3 "$M" apply-proposal proposal.json --confirm`: CLI показывает точное содержимое и требует ввести CREATE. Никакого выполнения proposal агентом. Обновите optional skill `kelvin-team/SKILL.md` в существующем разрешённом workspace OpenClaw по Block 01. Действующие `delegate` и `assignment` остаются неизменными.

## 4. Навыки и память

```sh
python3 "$M" skills BOT_ID
python3 "$M" skill-install BOT_ID code-review 'Reviewed local instructions' --confirm < SKILL.md
# после чтения исходника/проверки warnings:
python3 "$M" skill-enable BOT_ID code-review --confirm
python3 "$M" skill-disable BOT_ID code-review --confirm
python3 "$M" memory BOT_ID MEMORY.md
printf '%s' 'Reviewed notes' | python3 "$M" memory-write BOT_ID MEMORY.md HASH_FROM_READ --confirm
```

Оригинальный skill-template принимает валидный SKILL.md, импорт в disabled; проверка имени и ограничений делается upstream. Не путать навыки с доступом к сервисам. Память только через оригинальный memory/file с expectedHash, отказ при конфликте; пути `MEMORY.md` или `memory/<name>.md` (проверьте исходное описание поля `hash`). Состояние не дублируется в новой БД. Не сохранять пароли, ключи или токены.

## 5. Прямой чат, группа, остановка и owner approvals

```sh
python3 "$M" thread-create BOT_ID 'Review' --confirm
python3 "$M" history BOT_ID THREAD_ID
SEND_ID=$(python3 "$M" send-id)
printf '%s' 'Проверь архитектуру' | python3 "$M" send BOT_ID THREAD_ID "$SEND_ID" --confirm
python3 "$M" room-create 'iumrah Team' DEV_ID RESEARCH_ID SMM_ID --confirm
python3 "$M" roster
python3 "$M" room-history ROOM_ID ROOM_THREAD_ID
SEND_ID=$(python3 "$M" send-id)
printf '%s' 'Подготовь анализ рынка' | python3 "$M" room-send ROOM_ID ROOM_THREAD_ID "$SEND_ID" RESEARCH_ID --confirm
python3 "$M" room-members ROOM_ID DEV_ID RESEARCH_ID SMM_ID --confirm
python3 "$M" stop BOT_ID THREAD_ID --turn TURN_ID --confirm
python3 "$M" room-stop ROOM_ID ROOM_THREAD_ID --confirm
```

Чаты создаются через оригинальные API; в комнате responder=mentions, 1–4 специалиста по умолчанию. Не повторяйте одну задачу через room-send и delegate. sendId хранится у вызывающего клиента — записать его до отправки; после сетевой ошибки проверить history/очередь, не генерировать новый ID для того же сообщения. 202 означает принято, а не выполнено. Stop действует на указанную переписку (если указан turn — конкретный turn). Для approve/deny/answer сначала внимательно прочитайте карточку из history/room-history, затем `python3 "$M" respond THREAD_ID REQUEST_ID deny --confirm` (или `allow`/`answer`, только интерактивный терминал). Allow требует дополнительно ввести ALLOW; для карточки skill review нужен `--reviewed-sha256` если upstream требует. Никаких permanent approvals или rememberCommand. Не подтверждать непонятную операцию. Upstream определяет окончательный outcome; ответ не гарантирует успех. История в консоли показывает последние 50 сообщений, UI streaming/pagination не реализованы.

## 6. Acceptance

1. Сборка Node 24 + pnpm и запуск из Block 01, `status` и реальный `models`.
2. Owner session, привязка Chief, три настоящих провайдера и три тестовых бота с read-only задачами. Убедиться, что модель и ID соответствуют настройкам и fallback отсутствует, ответы сохраняются после перезапуска.
3. Проверить прямые и групповые сообщения, делегирование через установленный OpenClaw skill, получение результата, stop, отказ/подтверждение карточки, архивацию/восстановление, memory conflict. Проверить, что не запускается второй Kelvin, а отклонение внешней capability на админ-маршрутах сохраняется.
4. Проверить CPU/RAM на Intel 8 GB одновременно с OpenClaw/Spyder; не поднимать concurrency до замеров. Проверить собственный iOS CI отдельно (файлы не изменялись).

Это исходный накопительный технический пакет, а не подтверждённый production deploy. В среде Linux невозможно проверить Node 24 + оригинальный pnpm install, macOS, Xcode, настоящие OAuth и E2E. Точные результаты — CHECKS-02.txt.
