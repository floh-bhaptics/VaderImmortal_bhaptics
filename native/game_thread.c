/* game_thread.dll: makes UE4SS 3.0.1 work in Vader Immortal, and makes sure that the game closes.
 *
 * 1) prepare(address of an object) compares the function that UE4SS uses as ProcessEvent with
 *    the exe. UE4SS takes it from a fixed place in the table of virtual functions, which can be
 *    different in a modified engine. If it is, the right one is searched nearby and set.
 * 2) start_pump(true) runs the ExecuteInGameThread() callbacks of UE4SS from the message queue of
 *    the game thread, about once per frame. UE4SS itself only runs them when its hook of
 *    ProcessEvent works, and that never happened here.
 * 3) is_game_thread(true) tells the mod if it is running in the game's main thread. The hook of
 *    UE4SS would also run callbacks in worker threads, where using objects can crash the game.
 * 4) Windows tells the DLLs about the end of a process in reverse order, so this one is told
 *    before UE4SS and the bHaptics library, and ends the process without their cleanup, which
 *    sometimes hangs. The game has saved everything by then. If the game doesn't even get that
 *    far, a thread ends it 15 seconds after its window is gone.
 *
 * Everything is written to game_thread.log next to this file.
 *
 * The functions don't need the Lua library: the return value is the number of results, which are
 * taken from the top of the stack. So they return their argument for yes and nothing for no.
 *
 * Build in a "x64 Native Tools Command Prompt for VS":
 *   cl /O2 /GS- /LD game_thread.c /link kernel32.lib user32.lib /OUT:..\lib\game_thread.dll
 * or with MinGW:
 *   x86_64-w64-mingw32-gcc -O2 -s -shared -o ../lib/game_thread.dll game_thread.c -luser32
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

typedef unsigned char Byte;

static volatile DWORD gameThread = 0;
static HINSTANCE self;

static void Log(const char *format, ...)
{
    static BOOL append = FALSE;
    char path[MAX_PATH + 32], *name;
    va_list args;
    FILE *file;
    DWORD length = GetModuleFileNameA(self, path, MAX_PATH);
    if (length == 0 || length >= MAX_PATH || (name = strrchr(path, '\\')) == NULL) return;
    strcpy(name + 1, "game_thread.log");
    file = fopen(path, append ? "a" : "w");
    if (file == NULL) return;
    append = TRUE;
    va_start(args, format);
    vfprintf(file, format, args);
    va_end(args);
    fputc('\n', file);
    fclose(file);
}

/* ---- 1) ProcessEvent ---------------------------------------------------------------------- */

#define PROCESS_EVENT "?ProcessEventInternal@UObject@Unreal@RC@@2V?$Function@$$A6AXPEAVUObject@Unreal@RC@@PEAVUFunction@23@PEAX@Z@3@A"
#define VTABLE_MAP    "?VTableLayoutMap@UObject@Unreal@RC@@2V?$unordered_map@V?$basic_string@_WU?$char_traits@_W@std@@V?$allocator@_W@2@@std@@IU?$hash@V?$basic_string@_WU?$char_traits@_W@std@@V?$allocator@_W@2@@std@@@2@U?$equal_to@V?$basic_string@_WU?$char_traits@_W@std@@V?$allocator@_W@2@@std@@@2@V?$allocator@U?$pair@$$CBV?$basic_string@_WU?$char_traits@_W@std@@V?$allocator@_W@2@@std@@I@std@@@2@@std@@A"
#define CALLBACKS     "?ProcessEventPreCallbacks@StaticStorage@Hook@Unreal@RC@@2V?$vector@V?$function@$$A6AXPEAVUObject@Unreal@RC@@PEAVUFunction@23@PEAX@Z@std@@V?$allocator@V?$function@$$A6AXPEAVUObject@Unreal@RC@@PEAVUFunction@23@PEAX@Z@std@@@2@@std@@A"
#define CODE_BYTES 32

/* Integer argument of a Lua 5.4 function, or 0 */
static Byte *AddressArgument(void *L)
{
    Byte *callInfo = *(Byte **)((Byte *)L + 0x20);
    Byte *value = *(Byte **)callInfo + 16;
    if (value >= *(Byte **)((Byte *)L + 0x10) || value[8] != 3) return NULL;     /* LUA_VNUMINT */
    return *(Byte **)value;
}

static IMAGE_NT_HEADERS *Headers(Byte *module)
{
    return (IMAGE_NT_HEADERS *)(module + ((IMAGE_DOS_HEADER *)module)->e_lfanew);
}

/* Section of the exe that an address is in, or NULL */
static IMAGE_SECTION_HEADER *SectionOf(Byte *exe, Byte *address)
{
    IMAGE_NT_HEADERS *headers = Headers(exe);
    IMAGE_SECTION_HEADER *section = IMAGE_FIRST_SECTION(headers);
    int i;
    for (i = 0; i < headers->FileHeader.NumberOfSections; i++, section++) {
        Byte *start = exe + section->VirtualAddress;
        if (address >= start && address < start + section->Misc.VirtualSize) return section;
    }
    return NULL;
}

/* First bytes of a function as they are in the file: a hook has already changed the memory */
static BOOL OriginalCode(Byte *exe, HANDLE file, Byte *function, Byte *code)
{
    IMAGE_SECTION_HEADER *section = SectionOf(exe, function);
    DWORD offset, read = 0;
    if (section == NULL || !(section->Characteristics & IMAGE_SCN_MEM_EXECUTE)) return FALSE;
    offset = (DWORD)(function - exe) - section->VirtualAddress;
    if (offset + CODE_BYTES > section->SizeOfRawData) return FALSE;
    SetFilePointer(file, section->PointerToRawData + offset, NULL, FILE_BEGIN);
    return ReadFile(file, code, CODE_BYTES, &read, NULL) && read == CODE_BYTES;
}

/* UE4SS: std::unordered_map<std::wstring, uint32>, a linked list of its entries */
static DWORD *LayoutEntry(Byte *map, const wchar_t *name)
{
    Byte *end = *(Byte **)(map + 8), *node;
    size_t length = wcslen(name);
    for (node = *(Byte **)end; node != end; node = *(Byte **)node) {
        wchar_t *text = *(size_t *)(node + 0x28) >= 8 ? *(wchar_t **)(node + 0x10) : (wchar_t *)(node + 0x10);
        if (*(size_t *)(node + 0x20) == length && memcmp(text, name, length * sizeof(wchar_t)) == 0)
            return (DWORD *)(node + 0x30);
    }
    return NULL;
}

/* In a plain UObject, the functions after ProcessEvent are GetFunctionCallspace, which returns
 * a constant for "local", and CallRemoteFunction, which returns false. ProcessEvent itself is a big one. */
static BOOL ReturnsLocal(const Byte *code)
{
    return code[0] == 0xB8 && (code[1] == 1 || code[1] == 2) && memcmp(code + 2, "\x00\x00\x00\xC3", 4) == 0;
}
static BOOL ReturnsFalse(const Byte *code) { return memcmp(code, "\x32\xC0\xC3", 3) == 0; }
static BOOL IsBig(const Byte *code)
{
    int i;
    for (i = 0; i < 16; i++) if (code[i] == 0xC3 || code[i] == 0xCC) return FALSE;
    return code[0] != 0xC2 && code[0] != 0xE9;
}

#define AROUND 12

__declspec(dllexport) int prepare(void *L)
{
    HMODULE ue4ss = GetModuleHandleA("UE4SS.dll");
    Byte *exe = (Byte *)GetModuleHandleA(NULL), *object = AddressArgument(L), **vtable;
    Byte **processEvent = ue4ss ? (Byte **)GetProcAddress(ue4ss, PROCESS_EVENT) : NULL;
    Byte *map = ue4ss ? (Byte *)GetProcAddress(ue4ss, VTABLE_MAP) : NULL;
    Byte code[2 * AROUND + 3][CODE_BYTES];
    BOOL known[2 * AROUND + 3];
    DWORD *entry;
    char path[MAX_PATH];
    HANDLE file;
    int i, k, index, found = -1, matches = 0;

    if (object == NULL || processEvent == NULL || map == NULL || (entry = LayoutEntry(map, L"ProcessEvent")) == NULL) {
        Log("prepare: argument type 0x%02X", *(Byte **)((Byte *)L + 0x20) ? (**(Byte ***)((Byte *)L + 0x20))[24] : 0);
        Log("prepare: missing object %p, ProcessEvent %p or layout %p", (void *)object, (void *)processEvent, (void *)map);
        return 0;
    }
    vtable = *(Byte ***)object;
    index = (int)(*entry / 8);
    Log("Exe at %p, object %p, table exe+%llX, UE4SS uses entry %d (exe+%llX), hooked address exe+%llX", (void *)exe,
        (void *)object, (ULONGLONG)((Byte *)vtable - exe), index, (ULONGLONG)(vtable[index] - exe), (ULONGLONG)(processEvent[2] - exe));

    GetModuleFileNameA(NULL, path, MAX_PATH);
    file = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    if (file == INVALID_HANDLE_VALUE) { Log("Can't read %s", path); return 0; }
    for (i = 0; i < 2 * AROUND + 3; i++) {
        Byte **slot = vtable + index - AROUND + i;
        char text[CODE_BYTES * 3 + 1];
        known[i] = slot >= vtable && SectionOf(exe, (Byte *)slot) != NULL && OriginalCode(exe, file, *slot, code[i]);
        text[0] = 0;
        if (known[i]) for (k = 0; k < CODE_BYTES; k++) sprintf(text + 3 * k, "%02X ", code[i][k]);
        Log("%c %3d  exe+%08llX  %s", i == AROUND ? '>' : ' ', index - AROUND + i, known[i] ? (ULONGLONG)(*slot - exe) : 0, text);
    }
    CloseHandle(file);
    if (known[AROUND]) {        /* still the original code, or did the hook change it? */
        BOOL same = memcmp(vtable[index], code[AROUND], 16) == 0;
        Log("Entry %d is %s", index, same ? "NOT hooked" : "hooked");
    }

    for (i = 0; i < 2 * AROUND + 1; i++) {
        if (known[i] && known[i + 1] && known[i + 2] && IsBig(code[i]) && ReturnsLocal(code[i + 1]) && ReturnsFalse(code[i + 2])) {
            found = i;
            matches++;
        }
    }
    if (matches == 1) {
        if (found == AROUND) { Log("ProcessEvent is right."); return 1; }
        index += found - AROUND;
        Log("ProcessEvent is entry %d, corrected.", index);
        *entry = (DWORD)index * 8;
        processEvent[0] = processEvent[1] = processEvent[2] = vtable[index];
        return 1;
    }
    Log("ProcessEvent not recognized (%d matches).", matches);
    return 0;
}

/* ---- 2) Running callbacks in the game thread ---------------------------------------------- */

static BOOL CALLBACK FindGameWindow(HWND window, LPARAM found)     /* found: DWORD for its thread */
{
    char name[32];
    DWORD process = 0;
    DWORD thread = GetWindowThreadProcessId(window, &process);
    if (process == GetCurrentProcessId() && GetClassNameA(window, name, sizeof(name)) > 0
        && lstrcmpA(name, "UnrealWindow") == 0) {
        *(DWORD *)found = thread;
        return FALSE;
    }
    return TRUE;
}

typedef struct { Byte *begin, *end, *capacity; } Vector;    /* std::vector of 64 byte std::function */
static Vector *callbacks = NULL;
static size_t firstCallback = 0;
static volatile LONG waiting = 0;
static HHOOK messageHook = NULL;

static LRESULT CALLBACK OnMessage(int code, WPARAM removed, LPARAM message)
{
    static BOOL busy = FALSE;
    if (code == HC_ACTION && removed == PM_REMOVE && !busy && InterlockedExchange(&waiting, 0)) {
        static ULONGLONG runs = 0;
        size_t i;
        busy = TRUE;
        if (runs++ == 0) Log("Callbacks run in thread %lu, game thread is %lu", GetCurrentThreadId(), gameThread);
        for (i = firstCallback; callbacks->begin + 64 * i < callbacks->end; i++) {
            void *function = *(void **)(callbacks->begin + 64 * i + 56), *none = NULL;
            if (function != NULL) {
                typedef void (*DoCall)(void *, void **, void **, void **);
                (*(DoCall **)function)[2](function, &none, &none, &none);
            }
        }
        busy = FALSE;
    }
    return CallNextHookEx(messageHook, code, removed, message);
}

static DWORD WINAPI Pump(LPVOID unused)
{
    ULONGLONG posted = 0;
    DWORD window = 0;
    int i;
    (void)unused;
    for (i = 0; i < 600 && window == 0; i++) {      /* up to a minute */
        EnumWindows(FindGameWindow, (LPARAM)&window);
        if (window == 0) Sleep(100);
    }
    Log("Game window is in thread %lu, first thread is %lu", window, gameThread);
    if (window != 0) gameThread = window;
    messageHook = SetWindowsHookExW(WH_GETMESSAGE, OnMessage, self, gameThread);
    if (messageHook == NULL) { Log("SetWindowsHookEx failed: %lu", GetLastError()); return 0; }
    Log("Waiting for the game's message queue");
    for (;;) {
        ULONGLONG now = GetTickCount64();
        /* One message at a time, a new one if the last got lost while the game was loading */
        if (!waiting || now - posted > 1000) {
            InterlockedExchange(&waiting, 1);
            PostThreadMessageW(gameThread, WM_NULL, 0, 0);
            posted = now;
        }
        Sleep(4);
    }
}

/* Has to be called before the first ExecuteInGameThread() */
__declspec(dllexport) int start_pump(void *L)
{
    HMODULE ue4ss = GetModuleHandleA("UE4SS.dll");
    HANDLE thread;
    (void)L;
    callbacks = ue4ss ? (Vector *)GetProcAddress(ue4ss, CALLBACKS) : NULL;
    if (callbacks == NULL || gameThread == 0) { Log("start_pump: callbacks %p, thread %lu", (void *)callbacks, gameThread); return 0; }
    firstCallback = (callbacks->end - callbacks->begin) / 64;   /* only run what this mod adds */
    thread = CreateThread(NULL, 0, Pump, NULL, 0, NULL);
    if (thread == NULL) return 0;
    CloseHandle(thread);
    return 1;
}

/* ---- 3) and 4) Game thread and closing ------------------------------------------------------ */

/* The first thread of the process: Unreal uses it as the game thread */
static DWORD OldestThread(void)
{
    DWORD oldest = 0, process = GetCurrentProcessId();
    ULONGLONG oldestTime = ~0ULL;
    THREADENTRY32 entry;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    entry.dwSize = sizeof(entry);
    if (Thread32First(snapshot, &entry)) {
        do {
            HANDLE thread;
            FILETIME created, exited, kernel, user;
            if (entry.th32OwnerProcessID != process) continue;
            thread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ThreadID);
            if (thread == NULL) continue;
            if (GetThreadTimes(thread, &created, &exited, &kernel, &user)) {
                ULONGLONG time = ((ULONGLONG)created.dwHighDateTime << 32) | created.dwLowDateTime;
                if (time < oldestTime) {
                    oldestTime = time;
                    oldest = entry.th32ThreadID;
                }
            }
            CloseHandle(thread);
        } while (Thread32Next(snapshot, &entry));
    }
    CloseHandle(snapshot);
    return oldest;
}

static DWORD WINAPI WatchGameWindow(LPVOID unused)
{
    int missing = -1;       /* seconds since the window is gone, -1 until there is one */
    (void)unused;
    while (missing < 15) {
        DWORD found = 0;
        Sleep(1000);
        EnumWindows(FindGameWindow, (LPARAM)&found);
        if (found) missing = 0;
        else if (missing >= 0) missing++;
    }
    TerminateProcess(GetCurrentProcess(), 0);
    return 0;
}

__declspec(dllexport) int is_game_thread(void *L)
{
    (void)L;
    if (gameThread == 0) {
        HANDLE thread = CreateThread(NULL, 0, WatchGameWindow, NULL, 0, NULL);
        if (thread != NULL) CloseHandle(thread);
        gameThread = OldestThread();
    }
    return GetCurrentThreadId() == gameThread ? 1 : 0;
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved)
{
    self = instance;
    /* reserved isn't NULL if the whole process ends */
    if (reason == DLL_PROCESS_DETACH && reserved != NULL) TerminateProcess(GetCurrentProcess(), 0);
    return TRUE;
}
