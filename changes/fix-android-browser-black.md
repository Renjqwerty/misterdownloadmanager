### Fixed

- **Android: the browser opens without freezing the app** ([#3532](https://github.com/anefzaoui/misterdownloadmanager/issues/3532)):
  the first time the built-in browser opened after the app started, Android's browser engine
  started before the browser's screen was drawn, long enough on a slow phone for Android to say
  that MDM isn't responding. The screen now shows at once, with a spinner until the page is ready.
  A page that stays black on some phones is still being looked into.
