#!/bin/bash
cd "$(dirname "$0")" || exit 1
if [ ! -x "WAVEFAVE.app/Contents/MacOS/WAVEFAVE" ] || [ WavefaveApp.swift -nt "WAVEFAVE.app/Contents/MacOS/WAVEFAVE" ]; then
  echo "Собираю WAVEFAVE…"
  /usr/bin/swiftc -parse-as-library -O WavefaveApp.swift -o WAVEFAVE || exit 1
  /bin/mkdir -p WAVEFAVE.app/Contents/MacOS
  /bin/cp WAVEFAVE WAVEFAVE.app/Contents/MacOS/WAVEFAVE
  /bin/chmod +x WAVEFAVE.app/Contents/MacOS/WAVEFAVE
fi
if ! /usr/bin/curl -s --max-time 2 http://127.0.0.1:49376/status >/dev/null; then
  echo "Запускаю помощника радио…"
  /usr/bin/nohup /usr/bin/python3 radio-helper.py > "${TMPDIR:-/tmp}/wavefave-radio-helper.log" 2>&1 &
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    /bin/sleep 1
    /usr/bin/curl -s --max-time 2 http://127.0.0.1:49376/status >/dev/null && break
  done
fi
/usr/bin/open ./WAVEFAVE.app
echo "WAVEFAVE открыт."
