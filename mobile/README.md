# «Останній автобус» · Flutter

Мобільний застосунок для Android та iOS. Для перевірки дизайну доступний запуск у Chrome.
Демонстраційні сценарії обчислено Python-моделлю та вбудовано в застосунок.
На телефоні вони працюють офлайн.

```console
flutter pub get
flutter run
flutter test
```

Для браузерного перегляду: `flutter run -d chrome`. Android-збірку збирають командою `flutter build apk` з налаштованим Android SDK; iOS-збірку — на macOS з Xcode.

Щоб замість демонстраційних сценаріїв читати модель через API, запусти застосунок із `--dart-define=API_BASE_URL=https://your-api-host.example`. Сервер повинен бути доступний з пристрою. Для фізичного Android-пристрою можна також використати `adb reverse tcp:8000 tcp:8000` і `--dart-define=API_BASE_URL=http://127.0.0.1:8000` у режимі налагодження: локальний сервер навмисно слухає лише loopback.

Після зміни селища, сценаріїв або алгоритмів виконай **із кореня репозиторію** `python export_mobile_data.py`: ця команда оновлює `assets/scenarios.json`.

[Промпт для Figma Make](../FIGMA_PROMPT.md) · [Опис моделі та API](../README.md)
