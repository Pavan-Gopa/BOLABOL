# BOLABOL 1.1.1

This update fixes HUD language/translation behavior on GigaAM models, connects offline **Hy-MT2 1.8B** translation to both **Raw (`R`)** and **Polishing (`1`/`2`)**, speeds up local MLX polishing with a warm worker, adds **Gemma 4 E4B** and **Gemma 4 26B-A4B MoE**, and fixes model deletion controls.

### What's changed

- **HUD translation fix**: Polishing modes (`1`/`2`) on **GigaAM v4** and **GigaAM Multilingual v2** now accurately display `A` (auto) or the selected target letter instead of stale ASR source labels (`R`/`E`).
- **Offline Hy-MT2 in dictation**: Selecting and installing **Hy-MT2 1.8B** now enables offline translation directly in **Raw (`R`)** mode and after source-language polishing (`1`/`2`). Toggle polishing-translation routing in **Settings → Local Models**, where Hy-MT2 now also has download progress and a Delete button.
- **Gemma 4 & faster local MLX polishing**: Upgraded to `mlx-swift` `0.33.1` and `mlx-swift-lm` `3.33.0`, added **Gemma 4 E4B 4-bit** (`~5.2 GB`) and **Gemma 4 26B-A4B MoE 4-bit** (`~15.4 GB`), stripped Gemma 4 `<|channel>thought … <channel|>` blocks, and added a persistent warm MLX worker daemon with 5-minute idle eviction.
- **Readable Delete buttons & scanned model cleanup**: Fixed unlabeled destructive buttons in **Settings → Polishing** and **Settings → Local Models**. Removing a scanned custom model now lets you either move its files to the Trash or hide it persistently from future scans.

### Update

Choose **Bolabol → Check for Updates…** or download [BOLABOL.dmg](https://github.com/Pavan-Gopa/BOLABOL/releases/download/v1.1.1/BOLABOL.dmg) and drag Bolabol to Applications. Requires Apple Silicon and macOS 14 or later (GigaAM v4 and Multilingual v2 require macOS 15 or later).

---

## Вышел BOLABOL 1.1.1

Обновление исправляет работу виджета HUD и перевода на моделях GigaAM, подключает оффлайн-перевод **Hy-MT2 1.8B** к режимам **Raw (`R`)** и **Полишинг (`1`/`2`)**, ускоряет локальный MLX-полишинг, добавляет **Gemma 4 E4B** и **Gemma 4 26B-A4B MoE** и исправляет удаление моделей.

- **Исправлен виджет HUD**: в режимах полишинга (`1`/`2`) на **GigaAM v4** и **GigaAM Multilingual v2** верхняя кнопка теперь честно показывает `A` или выбранный язык перевода вместо залипших `R`/`E`.
- **Оффлайн-перевод Hy-MT2 при диктовке**: установленный **Hy-MT2 1.8B** теперь переводит напрямую в режиме **Raw (`R`)**, а также после полишинга (`1`/`2`). В **Settings → Local Models** добавлены переключатель маршрутизации, прогресс-бар загрузки и кнопка удаления.
- **Gemma 4 и тёплый MLX-воркер**: обновлены `mlx-swift` `0.33.1` и `mlx-swift-lm` `3.33.0`, добавлены **Gemma 4 E4B 4-bit** (`~5.2 GB`) и **Gemma 4 26B-A4B MoE 4-bit** (`~15.4 GB`), добавлена очистка reasoning-блоков Gemma 4 и фоновый тёплый воркер (автовыгрузка через 5 минут простоя).
- **Удаление моделей**: исправлены серые кнопки без подписи в **Settings → Polishing** и **Settings → Local Models**; для найденных локальных моделей теперь можно выбрать **«Удалить файлы (в Корзину)»** или **«Только скрыть из списка»**.

Обновиться можно в меню **Bolabol → Check for Updates…** или скачать [BOLABOL.dmg](https://github.com/Pavan-Gopa/BOLABOL/releases/download/v1.1.1/BOLABOL.dmg). Требуется Mac с Apple Silicon и macOS 14 или новее (обе новые GigaAM требуют macOS 15+).
