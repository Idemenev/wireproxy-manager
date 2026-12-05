# Wireproxy Manager v0.2.0 — установка и обновление

Сборка: тег `v0.2.0`, `Scripts/make-app.sh` в чистом рабочем дереве тега,
результат — `build/release/v0.2.0/WireproxyManager.app`. Бандл:
`local.wireproxy-manager`, версия 0.2.0 (2), arm64, macOS 27 и новее,
локальная подпись (ad-hoc) с hardened runtime, без entitlements. Тег
`v0.2.0` — коммит `03df41a`. SHA-256 исполняемого файла:
`a83ad1238379dd27665982e94335a58dc42babe835e50636288bf764cb009e7c`.

Новое в 0.2.0:

- при запуске Manager wireproxy запускается сам, если пути к исполняемому
  файлу и конфигурации заданы; Stop не запоминается — при следующем запуске
  Manager прокси снова запускается
  ([003-auto-start](specs/003-auto-start/spec.md));
- значок приложения и значок в строке меню
  ([002-amnezia-icons](specs/002-amnezia-icons/spec.md)).

Предыдущая версия: v0.1.0 — тег `v0.1.0` (коммит `1339151`), версия 0.1.0
(1), SHA-256 исполняемого файла
`97f2de02abb59079415fcc57a675b8e08a7b48941bc9d959b00a74915c625587`.

## Что сохраняется

Данные приложения хранятся вне бандла и при установке или замене бандла не
меняются:

- настройки — домен `local.wireproxy-manager`
  (`~/Library/Preferences/local.wireproxy-manager.plist`): пути к wireproxy и
  конфигурации, адрес проверки;
- логи, запись экземпляра и блокировка — `~/Library/Application Support/WireproxyManager/`;
- исполняемый файл wireproxy и его конфигурация — на своих местах, приложение
  их только читает.

Эти файлы и каталоги не удалять и не переносить.

## Особенности

- Одновременно работает только одна копия приложения: вторая завершается и
  работающую не трогает. Поэтому старую копию нужно закрыть до запуска новой.
- Quit останавливает управляемый wireproxy: между Quit старой копии и запуском
  прокси в новой туннеля нет — обычно несколько секунд. Если через туннель
  работает Claude или браузер, на это время ничего не отправлять.
- Подпись локальная, не Developer ID: `spctl` бандл отклоняет. Это не мешает
  запуску, пока у файлов нет атрибута карантина: копировать бандл только
  командой `ditto`, без браузера, AirDrop и почты. Если карантин всё же
  появился (`xattr -p com.apple.quarantine <бандл>` выводит значение), в
  Finder: правый щелчок по приложению → Open. Gatekeeper не отключать.
- Запускать по пути (`open ~/Applications/WireproxyManager.app`): копий с
  одним идентификатором несколько (`build/…`), и `open -a` может выбрать не ту.

## Первая установка в ~/Applications

Команды — из корня репозитория `~/src/wireproxy-manager`.

1. Скопировать бандл. Работающий Manager это не затрагивает. Если
   `~/Applications/WireproxyManager.app` уже есть — это обновление (ниже).

   ```bash
   mkdir -p ~/Applications && ditto build/release/v0.2.0/WireproxyManager.app ~/Applications/WireproxyManager.app
   ```

2. Проверить копию — ожидается `valid on disk`, `satisfies its Designated
   Requirement`, затем `0.2.0` и `2`:

   ```bash
   codesign --verify --deep --strict --verbose=2 ~/Applications/WireproxyManager.app; /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' ~/Applications/WireproxyManager.app/Contents/Info.plist
   ```

3. Переключение (туннель прерывается на несколько секунд). В меню работающего
   Manager выбрать Quit. Убедиться, что приложения и прокси нет — вывод обеих
   команд пустой:

   ```bash
   pgrep -lx WireproxyManager
   ```

   ```bash
   lsof -nP -iTCP:8088 -iTCP:1080 -sTCP:LISTEN
   ```

4. Запустить новую копию и проверить, откуда она запущена — ожидается путь в
   `~/Applications`:

   ```bash
   open ~/Applications/WireproxyManager.app
   ```

   ```bash
   ps -o pid=,command= -p "$(pgrep -x WireproxyManager)"
   ```

5. Start выбирать не нужно: если пути заданы, прокси запускается сам —
   `Starting`, затем `Running`, оба прокси — `Available`. Это и подтверждает,
   что настройки сохранились (пути видны в Settings…). В View Logs видны
   прежние записи. Если пути не заданы — `Process: Stopped` и подсказка
   выбрать файлы в Settings….

Копию в `build/` больше не запускать; она остаётся запасной. После перехода
на `~/Applications` пересборка `Scripts/make-app.sh` в репозитории
работающее приложение не затрагивает.

Автозапуск при входе — по желанию, средствами системы: System Settings →
General → Login Items → `+` → `~/Applications/WireproxyManager.app`. С 0.2.0
вместе с Manager запускается и прокси.

## Обновление до новой версии

На примере версии `vX.Y.Z` (тег в репозитории).

1. Собрать бандл из тега в отдельном рабочем дереве — работающий бандл не
   затрагивается:

   ```bash
   WT="$(mktemp -d)/wpm" && git worktree add --detach "$WT" vX.Y.Z && (cd "$WT" && Scripts/make-app.sh) && mkdir -p build/release/vX.Y.Z && ditto "$WT/build/WireproxyManager.app" build/release/vX.Y.Z/WireproxyManager.app && git worktree remove "$WT"
   ```

2. Проверить подпись и версию новой сборки (команда шага 2 установки с путём
   `build/release/vX.Y.Z/WireproxyManager.app`).
3. Сохранить текущую копию вне `~/Applications` — для отката:

   ```bash
   mkdir -p ~/wpm-app-backup && ditto ~/Applications/WireproxyManager.app ~/wpm-app-backup/WireproxyManager-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ~/Applications/WireproxyManager.app/Contents/Info.plist).app
   ```

4. В меню Manager — Quit; проверить командами шага 3 установки, что
   приложения и прокси нет. Бандл заменять только после этого.
5. Заменить бандл:

   ```bash
   rm -r ~/Applications/WireproxyManager.app && ditto build/release/vX.Y.Z/WireproxyManager.app ~/Applications/WireproxyManager.app
   ```

6. Запустить, проверить путь и версию (шаги 4 и 2 установки). Начиная с
   0.2.0 Start выбирать не нужно: дождаться `Running` и `Available` (шаг 5
   установки).

**Откат**: Quit; проверить, что приложения и прокси нет; заменить бандл
сохранённой копией:

```bash
rm -r ~/Applications/WireproxyManager.app && ditto ~/wpm-app-backup/WireproxyManager-<версия>.app ~/Applications/WireproxyManager.app
```

Затем запустить; в версии 0.1.0 прокси сам не запускается — выбрать Start.
Настройки и логи при обновлении и откате не трогаются.
