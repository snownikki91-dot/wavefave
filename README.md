# WAVEFAVE

Лёгкий плеер интернет-радио и подкастов для macOS.

## Возможности

- Интернет-радио и подкасты
- Поиск, категории, избранное, недавние
- Интересные факты о станциях/исполнителях
- Таймер сна, мини-режим
- RU/EN интерфейс
- Поддержка проекта через Boosty и крипто

## Сборка

Проект собирается как нативное macOS SwiftUI-приложение (universal `x86_64 + arm64`).

```bash
swiftc -parse-as-library -target arm64-apple-macos13.0 -O -o WAVEFAVE-arm64 WavefaveApp.swift WavefaveSecrets.swift
swiftc -parse-as-library -target x86_64-apple-macos13.0 -O -o WAVEFAVE-x86_64 WavefaveApp.swift WavefaveSecrets.swift
lipo -create -output WAVEFAVE WAVEFAVE-arm64 WAVEFAVE-x86_64
```

## Секреты

`WavefaveSecrets.swift` в репозитории содержит пустые значения. Для включения отправки отчётов об ошибках укажите свои значения локально.

## Лицензия

TBD
