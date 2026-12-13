package io.github.yeetingwaterbottle.stylo2.haptics;

interface IPenFeedback {
    const int STOP = 0;
    const int PENCIL = 1;
    const int ERASER = 2;
    const int BALLPEN = 3;
    const int PEN = 4;
    const int MARKER = 5;
    const int READY = 0;
    const int MANUAL = 1;
    const int NOT_ALLOWED = 2;
    const int WATCHER_OFF = 3;
    const int BACKGROUND = 4;
    const int SERVICE_OFF = 5;
    const int DISCONNECTED = 6;
    const int DISABLED = 7;
    const int UNSUPPORTED = 8;
    const int PERMISSION_MISSING = 9;
    int prepare(int texture);
    oneway void contact(int texture);
    int status(int texture);
}
