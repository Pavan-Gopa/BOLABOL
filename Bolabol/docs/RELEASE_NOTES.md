# BOLABOL 1.1.3

Adds a clear **Local.AI** provider and local model picker to the main window toolbar, and fixes model download corruption/CPU overhead caused by orphaned background `curl` processes during updates and restarts.

### What's changed

- **Main window Local.AI selector**: The middle polishing dropdown now always includes **Local.AI** (replacing the truncated **Local MLX M…** label), and the right dropdown displays and switches between all downloaded local polishing models directly from the main window.
- **Clean download shutdown**: App termination and Sparkle updates now terminate tracked download child processes so orphaned `curl` processes never race against a resumed download.
- **Download file locking & SHA-256 verification**: Exclusive advisory file locks prevent concurrent writers to the same `.download` file, and Hugging Face LFS SHA-256 checksums are verified before activating downloaded weights.
- **Clearer progress & Cancel**: Model cards now show downloaded/total GB (`2.4 / 5.1 GB · 47%`), include a **Cancel** button that cleans up partial `.download` files, and throttle `UserDefaults` writes to reduce CPU usage.

### Update

Choose **Bolabol → Check for Updates…** or download [BOLABOL.dmg](https://github.com/Pavan-Gopa/BOLABOL/releases/download/v1.1.3/BOLABOL.dmg).

---

## Вышел BOLABOL 1.1.3

Добавлен понятный выбор **Local.AI** и локальной модели полишинга в верхней панели главного окна, а также исправлены гонки фоновых процессов `curl` и лишняя нагрузка на CPU при скачивании моделей.

- **Выбор Local.AI в главном окне**: в среднем списке провайдеров полишинга теперь всегда есть пункт **Local.AI** (вместо обрезанного **Local MLX M…**), а правый список позволяет выбирать конкретную скачанную локальную модель прямо из главного окна.
- **Корректное завершение загрузок**: при выходе из приложения и обновлении через Sparkle все активные процессы загрузки завершаются — старый `curl` больше не пишет одновременно в тот же файл.
- **Блокировка файла и проверка SHA-256**: исключена одновременная запись в один `.download`-файл, а веса проверяются по SHA-256 с Hugging Face перед активацией.
- **Прогресс в ГБ и кнопка Cancel**: добавлен точный прогресс вида `2.4 / 5.1 GB · 47%`, кнопка **Cancel** с очисткой недокачанного файла и ограничение частоты сохранения прогресса для снижения нагрузки на CPU.

Обновиться можно прямо в приложении: **Bolabol → Check for Updates…** или скачать [BOLABOL.dmg](https://github.com/Pavan-Gopa/BOLABOL/releases/download/v1.1.3/BOLABOL.dmg).
