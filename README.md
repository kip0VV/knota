<p align="center"><img src="docs/images/icon.png" width="104" alt="knota"></p>
<h1 align="center">knota</h1>
<p align="center"><strong>Место для твоих мыслей.</strong><br>Локальные заметки, связанные идеи и личное рабочее пространство для macOS.</p>
<p align="center">
  <a href="https://github.com/kip0VV/knota/releases/tag/v0.13.0"><img alt="Релиз 0.13.0" src="https://img.shields.io/badge/release-v0.13.0-9DA879"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-353535">
  <img alt="Apple Silicon и Intel" src="https://img.shields.io/badge/architecture-arm64%20%2F%20x86__64-353535">
  <a href="https://github.com/kip0VV/knota/actions/workflows/quality.yml"><img alt="Quality CI" src="https://github.com/kip0VV/knota/actions/workflows/quality.yml/badge.svg?branch=main"></a>
</p>
<p align="center"><a href="https://github.com/kip0VV/knota/releases/latest"><strong>↓ Скачать для Mac</strong></a> · <a href="docs/guide.md">Руководство</a> · <a href="CHANGELOG.md">Что нового</a></p>

<p align="center"><img src="docs/qa/main-window-profiles/compact-settings/01-main-dark.png" width="900" alt="knota 0.13: компактная библиотека и открытая Markdown-заметка"></p>

## Одно пространство для работы с идеями

knota начинается с обычной заметки. Записывай мысли, собирай конспекты, связывай документы, планируй дела и возвращайся к работе с того же места. Приложение не привязывает данные к формату облачного сервиса: текст остаётся обычным файлом на твоём Mac.

| | Возможности |
| :--- | :--- |
| **Заметки** | Markdown, формулы LaTeX, таблицы, чек-листы, оглавление, история, полнотекстовый поиск, PDF. |
| **Доски и связи** | Отдельное свободное полотно с фигурами, изображениями и таблицами; именованные карты и связи между записями. |
| **Планирование** | План на день, полотно дат, напоминания, связанные материалы и виджеты macOS. |
| **Личное пространство** | Локальный профиль, дневная активность за 365 дней, недавние записи, завершённые дела. |
| **Персонализация** | Встроенные настройки, темы, акцент, шрифт, режим фокуса и сохранённые раскладки. |

## Рабочее пространство

<p align="center"><img src="docs/qa/four-fixes-snapshots/after/02-open-bottom-map.png" width="900" alt="Нижняя карта связей в открытой заметке"></p>

<table>
  <tr><th>Полный граф</th><th>Свободная доска</th></tr>
  <tr>
    <td align="center"><img src="docs/qa/bottom-map-snapshots/07-full-map.png" width="448" alt="Именованная карта связей"></td>
    <td align="center"><img src="docs/media/board-table-library-tree/table-clean-dark.png" width="448" alt="Редактируемая таблица на свободной доске"></td>
  </tr>
  <tr><th>Личный профиль</th><th>Настройки</th></tr>
  <tr>
    <td align="center"><img src="docs/qa/profile-approved-concept/final-picker/demo-profile-dark.png" width="448" alt="Личный профиль с дневной активностью и недавними записями"></td>
    <td align="center"><img src="docs/qa/profile-approved-concept/final-picker/demo-appearance-dark.png" width="448" alt="Встроенные настройки с выбором темы и предпросмотром"></td>
  </tr>
</table>

<details>
<summary>Виджеты macOS</summary>

<table>
  <tr><th>Полотно дат</th><th>План на день</th></tr>
  <tr>
    <td align="center"><img src="docs/media/widget-date-canvas-v0102.png" width="364" alt="Виджет событий и дат"></td>
    <td align="center"><img src="docs/media/widget-day-plan-v0102.png" width="364" alt="Виджет задач на день"></td>
  </tr>
  <tr><th>Список по датам</th><th>Избранные заметки</th></tr>
  <tr>
    <td align="center"><img src="docs/media/widget-date-list-v0102.png" width="170" alt="Компактный список ближайших дел"></td>
    <td align="center"><img src="docs/media/widget-favorites-v0102.png" width="170" alt="Избранные записи"></td>
  </tr>
</table>

</details>

Снимки сделаны в нативном приложении на демонстрационных данных. Инструкции: [руководство](docs/guide.md) · [доски](docs/free-canvas.md) · [материалы и карты](docs/guide.md#материалы-и-карты).

## Архитектура

knota — нативное приложение на **Swift и AppKit**. Редактор, библиотека, доски и планирование работают с общим локальным хранилищем. Чтение отображается через WebKit с локальными markdown-it и KaTeX; виджеты реализованы через WidgetKit.

```mermaid
flowchart LR
    A["Быстрая запись<br/>Редактор · Библиотека"] --> B["Локальная библиотека"]
    A --> C["WebKit<br/>Markdown · KaTeX"]
    D["Доски · Карты · Планирование"] <--> B
    B --> E["Markdown / TXT"]
    B --> F["Доски · изображения<br/>.simplenotes / метаданные"]
    D <--> G["WidgetKit<br/>журнал планирования"]
    H["Локальный профиль<br/>настройки macOS"] --> A
```

- **Твоя папка — источник данных.** Заметки можно открыть в другом Markdown-редакторе. Для полного переноса копируй библиотеку целиком, включая скрытую папку `.simplenotes` и вложенные ресурсы.
- **Без серверного аккаунта.** Профиль, история и настройки локальные; облачная синхронизация пока не реализована.
- **Приватность.** Опциональная системная блокировка скрывает содержимое интерфейса и ограничивает данные виджетов, но не шифрует файлы библиотеки.

[Архитектура и реализации](docs/architecture.md) · [Хранение профиля](docs/local-profile.md) · [Приватность](docs/local-profile-privacy.md)

## Установка

1. Скачай универсальный [DMG или ZIP](https://github.com/kip0VV/knota/releases/latest) версии **0.13.0 (build 84)**.
2. Перетащи knota в «Программы», открой приложение и выбери папку заметок.
3. Создай первую запись и сохрани её с **⌘S**.

Требования: macOS 14+, Apple Silicon или Intel. Сборка подписана Apple Development, но не нотариализована. Нативная приёмка выполнена на macOS 26 / M1; совместимость интерфейса с macOS 15 Intel проверена не полностью, четыре ограничения описаны в [релизе](https://github.com/kip0VV/knota/releases/tag/v0.13.0). Поддержка существующих библиотек SimpleNotes сохранена. [Первый запуск и разрешения](docs/guide.md#первый-запуск-и-macos).

## Разработка

- [Сборка и релизы](docs/maintainers.md) · [Дизайн-система](docs/design-system.md) · [CONTRIBUTING](CONTRIBUTING.md)
- [Архитектурная документация](docs/architecture.md) · [Карта тестов и ограничения](docs/testing.md)
- [Сообщить об ошибке или предложить идею](https://github.com/kip0VV/knota/issues)

GitHub CI проверяет метаданные, Markdown и экспорт; нативные регрессии запускаются локально на Mac командой `./scripts/test-current-release.sh`.
