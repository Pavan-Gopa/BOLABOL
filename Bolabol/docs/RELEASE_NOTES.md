# BOLABOL 1.1.0

You can now pick a single channel on a USB mixer, transcribe speech with GigaAM and translate English into Russian on your Mac. The models are optional downloads. Updating keeps your current providers and language settings.

### Choose what you record

Click the microphone next to **Record**. Select **System default** or choose a microphone or audio interface just for BOLABOL. For a multichannel device, open the menu again and pick a channel or **Mix all channels**. If a pinned input disappears, BOLABOL asks you to reconnect it or choose a new one.

### Dictate and translate offline

Open **Settings → Local Models** and download the models you want.

- **GigaAM v4** (483 MB) adds punctuation and capitalization to Russian dictation.
- **GigaAM Multilingual v2** (843 MB) recognizes 21 languages. Leave it on **Auto** or choose the input language.
- **Hy-MT2 1.8B** (1.02 GB) runs locally with MLX. Under **Translation**, click **Use** and set the target to **Русский**. Try **⌥2** for a quick translation or **⌥1** for the full window.

For a fully offline workflow, choose local speech recognition and local polishing, or turn polishing off. Hy-MT2 never retries a translation through a cloud service.

### Update

Choose **Bolabol → Check for Updates…** or download [BOLABOL.dmg](https://github.com/Pavan-Gopa/BOLABOL/releases/download/v1.1.0/BOLABOL.dmg) and drag Bolabol to Applications. Requires Apple Silicon and macOS 14 or later. Both new GigaAM models require macOS 15 or later.

---

## Вышел BOLABOL 1.1.0

Теперь можно записывать один канал USB-пульта, распознавать речь и переводить её с английского на русский прямо на Mac.

- **Выбор входа**. Нажмите на микрофон рядом с **Record**, выберите устройство и откройте меню ещё раз, чтобы выбрать канал. Bolabol запомнит его для следующих записей.
- **Распознавание**. Для русской диктовки с пунктуацией подойдёт **GigaAM v4**. Для английской речи и работы на разных языках выбирайте **GigaAM Multilingual v2** с автоопределением языка. Обе модели требуют macOS 15 или новее.
- **Перевод**. В **Settings → Local Models → Translation** скачайте **Hy-MT2 1.8B**, нажмите **Use** и выберите русский язык перевода. **⌥2** открывает быстрый перевод, **⌥1** — полное окно.

Модели скачиваются отдельно. Обновление сохраняет выбранные сервисы. Чтобы работать полностью локально, выберите локальное распознавание и отключите облачную редактуру текста или замените её локальной моделью.

Обновиться можно в меню **Bolabol → Check for Updates…**. Для первой установки скачайте [BOLABOL.dmg](https://github.com/Pavan-Gopa/BOLABOL/releases/download/v1.1.0/BOLABOL.dmg). Приложение работает на Mac с Apple Silicon и macOS 14 или новее.
