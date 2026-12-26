/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Blue in place of Previous's window: what Previous's SDL event and screen
 * files provide, and the BlueEmu calls.  Previous's main() runs on a thread
 * of ours, its 68k on a thread of its own, as in the program.
 */

#include <pthread.h>

#include <SDL3/SDL.h>

#include "main.h"
#include "configuration.h"
#include "event.h"
#include "screen.h"
#include "statusbar.h"
#include "dialog.h"
#include "keymap.h"
#include "video.h"
#include "../gui-sdl/sdlkeymap.h"

#include "BlueEmu.h"

#define WIDTH 1120
#define HEIGHT 832

extern uint8_t *NEXTVideo;
extern int previous_main(int argc, char *argv[]);

/* The state Previous expects of its screen. */
volatile bool bGrabMouse = false;
volatile bool bInFullScreen = false;
const int NeXT_SCRN_W = WIDTH;
const int NeXT_SCRN_H = HEIGHT;
int screen_w = WIDTH;
int screen_h = HEIGHT;

static char configPath[FILENAME_MAX];
static volatile int running;
static volatile int wantPaused;

static pthread_mutex_t frameLock = PTHREAD_MUTEX_INITIALIZER;
static uint32_t frame[WIDTH * HEIGHT];
static volatile uint32_t serial;

/* Input from the host, taken by the 68k thread. */
enum { MoveEvent, ButtonEvent, KeyEvent };
typedef struct { int type, a, b; } Input;

#define QUEUE 512
static pthread_mutex_t inputLock = PTHREAD_MUTEX_INITIALIZER;
static Input queue[QUEUE];
static int queueRead, queueWrite;

static void Put(int type, int a, int b)
{
  pthread_mutex_lock(&inputLock);
  int last = (queueWrite + QUEUE - 1) % QUEUE;
  if (type == MoveEvent && queueRead != queueWrite && queue[last].type == MoveEvent)
    {
      /* Only where the pointer ends up matters. */
      queue[last].a = a;
      queue[last].b = b;
    }
  else if ((queueWrite + 1) % QUEUE != queueRead)
    {
      queue[queueWrite] = (Input){ type, a, b };
      queueWrite = (queueWrite + 1) % QUEUE;
    }
  pthread_mutex_unlock(&inputLock);
}

/* ---- The mouse ------------------------------------------------------- */

/* The guest takes only movements, so where its pointer is has to be counted.
   It accelerates anything larger than STEP, or along both axes at once;
   pushing past an edge puts the count right again. */
#define STEP 2

static int atX = WIDTH / 2, atY = HEIGHT / 2;
static int toX = WIDTH / 2, toY = HEIGHT / 2;
static int placed;

static int Clamp(int v, int low, int high)
{
  return v < low ? low : v > high ? high : v;
}

/* One movement toward the target; false when the pointer is there. */
static bool Step(void)
{
  int dx = Clamp(toX - atX, -STEP, STEP);
  int dy = dx ? 0 : Clamp(toY - atY, -STEP, STEP);
  SDL_MouseMotionEvent m;

  if (dx == 0 && dy == 0)
    {
      return false;
    }
  SDL_zero(m);
  m.xrel = dx;
  m.yrel = dy;
  Keymap_MouseMove(&m);
  atX += dx;
  atY += dy;
  return true;
}

/* ---- Keys ------------------------------------------------------------ */

/* What Blue sends: a Mac keyboard's codes, Control as 0x36 and the arrows as
   0x3B to 0x3E.  The power key is NeXT's, which Previous has on Delete. */
static const SDL_Scancode scancodes[128] = {
  [0x00] = SDL_SCANCODE_A, [0x01] = SDL_SCANCODE_S, [0x02] = SDL_SCANCODE_D,
  [0x03] = SDL_SCANCODE_F, [0x04] = SDL_SCANCODE_H, [0x05] = SDL_SCANCODE_G,
  [0x06] = SDL_SCANCODE_Z, [0x07] = SDL_SCANCODE_X, [0x08] = SDL_SCANCODE_C,
  [0x09] = SDL_SCANCODE_V, [0x0a] = SDL_SCANCODE_NONUSBACKSLASH,
  [0x0b] = SDL_SCANCODE_B, [0x0c] = SDL_SCANCODE_Q, [0x0d] = SDL_SCANCODE_W,
  [0x0e] = SDL_SCANCODE_E, [0x0f] = SDL_SCANCODE_R, [0x10] = SDL_SCANCODE_Y,
  [0x11] = SDL_SCANCODE_T, [0x12] = SDL_SCANCODE_1, [0x13] = SDL_SCANCODE_2,
  [0x14] = SDL_SCANCODE_3, [0x15] = SDL_SCANCODE_4, [0x16] = SDL_SCANCODE_6,
  [0x17] = SDL_SCANCODE_5, [0x18] = SDL_SCANCODE_EQUALS,
  [0x19] = SDL_SCANCODE_9, [0x1a] = SDL_SCANCODE_7,
  [0x1b] = SDL_SCANCODE_MINUS, [0x1c] = SDL_SCANCODE_8,
  [0x1d] = SDL_SCANCODE_0, [0x1e] = SDL_SCANCODE_RIGHTBRACKET,
  [0x1f] = SDL_SCANCODE_O, [0x20] = SDL_SCANCODE_U,
  [0x21] = SDL_SCANCODE_LEFTBRACKET, [0x22] = SDL_SCANCODE_I,
  [0x23] = SDL_SCANCODE_P, [0x24] = SDL_SCANCODE_RETURN,
  [0x25] = SDL_SCANCODE_L, [0x26] = SDL_SCANCODE_J,
  [0x27] = SDL_SCANCODE_APOSTROPHE, [0x28] = SDL_SCANCODE_K,
  [0x29] = SDL_SCANCODE_SEMICOLON, [0x2a] = SDL_SCANCODE_BACKSLASH,
  [0x2b] = SDL_SCANCODE_COMMA, [0x2c] = SDL_SCANCODE_SLASH,
  [0x2d] = SDL_SCANCODE_N, [0x2e] = SDL_SCANCODE_M,
  [0x2f] = SDL_SCANCODE_PERIOD, [0x30] = SDL_SCANCODE_TAB,
  [0x31] = SDL_SCANCODE_SPACE, [0x32] = SDL_SCANCODE_GRAVE,
  [0x33] = SDL_SCANCODE_BACKSPACE, [0x35] = SDL_SCANCODE_ESCAPE,
  [0x36] = SDL_SCANCODE_LCTRL, [0x37] = SDL_SCANCODE_LGUI,
  [0x38] = SDL_SCANCODE_LSHIFT, [0x39] = SDL_SCANCODE_CAPSLOCK,
  [0x3a] = SDL_SCANCODE_LALT, [0x3b] = SDL_SCANCODE_LEFT,
  [0x3c] = SDL_SCANCODE_RIGHT, [0x3d] = SDL_SCANCODE_DOWN,
  [0x3e] = SDL_SCANCODE_UP, [0x41] = SDL_SCANCODE_KP_PERIOD,
  [0x43] = SDL_SCANCODE_KP_MULTIPLY, [0x45] = SDL_SCANCODE_KP_PLUS,
  [0x4b] = SDL_SCANCODE_KP_DIVIDE, [0x4c] = SDL_SCANCODE_KP_ENTER,
  [0x4e] = SDL_SCANCODE_KP_MINUS, [0x51] = SDL_SCANCODE_KP_EQUALS,
  [0x52] = SDL_SCANCODE_KP_0, [0x53] = SDL_SCANCODE_KP_1,
  [0x54] = SDL_SCANCODE_KP_2, [0x55] = SDL_SCANCODE_KP_3,
  [0x56] = SDL_SCANCODE_KP_4, [0x57] = SDL_SCANCODE_KP_5,
  [0x58] = SDL_SCANCODE_KP_6, [0x59] = SDL_SCANCODE_KP_7,
  [0x5b] = SDL_SCANCODE_KP_8, [0x5c] = SDL_SCANCODE_KP_9,
  [0x7f] = SDL_SCANCODE_DELETE,
};

static SDL_Keymod held;

static void Key(int code, int down)
{
  SDL_Scancode scancode = code >= 0 && code < 128 ? scancodes[code] : 0;
  SDL_Keymod modifier = 0;
  SDL_KeyboardEvent k;

  switch (scancode)
    {
    case SDL_SCANCODE_UNKNOWN: return;
    case SDL_SCANCODE_LCTRL: modifier = SDL_KMOD_LCTRL; break;
    case SDL_SCANCODE_LGUI: modifier = SDL_KMOD_LGUI; break;
    case SDL_SCANCODE_LSHIFT: modifier = SDL_KMOD_LSHIFT; break;
    case SDL_SCANCODE_LALT: modifier = SDL_KMOD_LALT; break;
    case SDL_SCANCODE_CAPSLOCK: modifier = SDL_KMOD_CAPS; break;
    default: break;
    }
  held = down ? held | modifier : held & ~modifier;
  SDL_zero(k);
  k.scancode = scancode;
  k.key = SDL_GetKeyFromScancode(scancode, SDL_KMOD_NONE, false);
  k.mod = held;
  if (down)
    {
      Keymap_KeyDown(&k);
    }
  else
    {
      Keymap_KeyUp(&k);
    }
}

/* ---- What Previous's event files provide ----------------------------- */

void GuiEvent_InitEventQueue(void)
{
}

/* On the 68k thread, 200 times a second.  A click or key waits until the
   pointer has arrived. */
void GuiEvent_EventQueueHandler(void)
{
  Input in;

  if (Step())
    {
      return;
    }
  pthread_mutex_lock(&inputLock);
  bool have = queueRead != queueWrite;
  if (have)
    {
      in = queue[queueRead];
      if (in.type != KeyEvent && !placed)
        {
          /* Into the corner first, so that the count starts right; the
             event stays queued until the pointer is there. */
          atX = WIDTH + 100;
          atY = HEIGHT + 100;
          toX = toY = 0;
          placed = 1;
          have = false;
        }
      else
        {
          queueRead = (queueRead + 1) % QUEUE;
        }
    }
  pthread_mutex_unlock(&inputLock);
  if (!have)
    {
      return;
    }
  switch (in.type)
    {
    case MoveEvent:
      /* An edge is worth overshooting. */
      toX = in.a <= 0 ? -40 : in.a >= WIDTH - 1 ? WIDTH + 39 : in.a;
      toY = in.b <= 0 ? -40 : in.b >= HEIGHT - 1 ? HEIGHT + 39 : in.b;
      atX = Clamp(atX, 0, WIDTH - 1);
      atY = Clamp(atY, 0, HEIGHT - 1);
      Step();
      break;
    case ButtonEvent:
      if (in.a)
        {
          Keymap_MouseDown(true);
        }
      else
        {
          Keymap_MouseUp(true);
        }
      break;
    case KeyEvent:
      Key(in.a, in.b);
      break;
    }
}

void GuiEvent_InitSpecialEvent(void)
{
}

static volatile int halted;

void GuiEvent_SendSpecialEvent(int type)
{
  if (type == SPECIAL_EVENT_HALT)
    {
      halted = 1;
    }
}

void GuiEvent_ResetKeys(void)
{
}

void GuiEvent_WarpMouse(void)
{
}

/* One big-endian RGBX4444 colour. */
static uint32_t Colour(uint16_t be)
{
  uint16_t c = SDL_Swap16BE(be);

  return 0xff000000u | (((c >> 12) & 0xf) * 0x11) << 16
    | (((c >> 8) & 0xf) * 0x11) << 8 | (((c >> 4) & 0xf) * 0x11);
}

static void Publish(void)
{
  if (NEXTVideo == NULL)
    {
      return;
    }
  pthread_mutex_lock(&frameLock);
  uint32_t *to = frame;
  if (!Video_Enabled())
    {
      for (int i = 0; i < WIDTH * HEIGHT; i++)
        {
          to[i] = 0xff000000u;
        }
    }
  else if (ConfigureParams.System.bColor)
    {
      const uint16_t *from = (const uint16_t *)NEXTVideo;
      int skip = ConfigureParams.System.bTurbo ? 0 : 32;

      for (int y = 0; y < HEIGHT; y++, from += skip)
        {
          for (int x = 0; x < WIDTH; x++)
            {
              *to++ = Colour(*from++);
            }
        }
    }
  else
    {
      /* Two bits a pixel, 0 white. */
      const uint8_t *from = NEXTVideo;
      int skip = ConfigureParams.System.bTurbo ? 0 : 32 / 4;

      for (int y = 0; y < HEIGHT; y++, from += skip)
        {
          for (int x = 0; x < WIDTH / 4; x++)
            {
              uint8_t b = *from++;

              for (int shift = 6; shift >= 0; shift -= 2)
                {
                  *to++ = 0xff000000u | ((~b >> shift) & 3) * 0x555555u;
                }
            }
        }
    }
  serial++;
  pthread_mutex_unlock(&frameLock);
}

/* Previous's main loop, on the thread main() is on. */
void GuiEvent_EventHandler(void)
{
  do
    {
      if (halted)
        {
          halted = 0;
          Main_RequestQuit(false);
        }
      if (wantPaused)
        {
          Main_PauseEmulation(false);
        }
      else if (!bEmulationActive && !bQuitProgram)
        {
          Main_UnPauseEmulation();
        }
      if (bEmulationActive)
        {
          Publish();
        }
      /* Only audio devices send events here, and nothing reads them. */
      SDL_FlushEvents(SDL_EVENT_FIRST, SDL_EVENT_LAST);
      SDL_Delay(33);
    }
  while (!(bEmulationActive || bQuitProgram));
}

void UI_Init(void)
{
  SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
  Keymap_Init();
}

void UI_UnInit(void)
{
}

void UI_Quit(void)
{
  SDL_Quit();
}

/* ---- What the screen, status bar and dialog files provide ------------ */

void Screen_EnterFullScreen(void) {}
void Screen_ReturnFromFullScreen(void) {}
void Screen_SetMouseGrab(bool grab) { (void)grab; }
void Screen_ShowMainWindow(void) {}
void Screen_TitlebarChanged(void) {}
void Screen_StatusbarMessage(const char *msg, uint32_t msecs) { (void)msg; (void)msecs; }
void Screen_StatusbarUpdate(void) {}
bool Screen_ShowCursor(bool show) { (void)show; return false; }
void Screen_CenterCursor(void) {}
void Screen_Reset(void) {}

void Statusbar_BlinkLed(drive_index_t drive) { (void)drive; }
void Statusbar_SetSystemLed(bool state) { (void)state; }
void Statusbar_SetDspLed(bool state) { (void)state; }
void Statusbar_SetNdLed(int state) { (void)state; }
void Statusbar_UpdateInfo(void) {}
void Statusbar_AddMessage(const char *msg, uint32_t msecs) { (void)msg; (void)msecs; }

/* There is nobody to ask: say what was wrong, and give up. */
bool DlgAlert_Notice(const char *text)
{
  fprintf(stderr, "Previous: %s\n", text);
  return true;
}

bool DlgAlert_Query(const char *text)
{
  fprintf(stderr, "Previous: %s\n", text);
  return false;
}

static void Missing(const char *what)
{
  fprintf(stderr, "Previous: %s is missing\n", what);
  bQuitProgram = true;
}

void DlgMissing_Rom(const char *type, char *name, const char *def, bool *enabled)
{
  (void)type; (void)def; (void)enabled;
  Missing(name);
}

void DlgMissing_Dir(const char *type, char *name, const char *def)
{
  (void)type; (void)def;
  Missing(name);
}

void DlgMissing_Disk(const char *type, int num, char *name, bool *ins, bool *wp)
{
  (void)type; (void)num; (void)ins; (void)wp;
  Missing(name);
}

int Dialog_MainDlg(bool *reset, bool *loaded)
{
  *reset = *loaded = false;
  return 0;
}

/* ---- The BlueEmu calls ----------------------------------------------- */

/* Previous's own error exit, on its main thread. */
void BlueEmuThreadExit(void)
{
  running = 0;
  pthread_exit(NULL);
}

static void *Emulate(void *unused)
{
  char name[] = "previous";
  char *argv[] = { name, configPath, NULL };

  (void)unused;
  previous_main(2, argv);
  running = 0;
  return NULL;
}

/* "vmdir" holds previous.cfg, written by the backend. */
int BlueEmuStart(const char *vmdir)
{
  static int started;
  pthread_t thread;

  if (started)
    {
      return 0;
    }
  snprintf(configPath, sizeof(configPath), "%s/previous.cfg", vmdir);
  running = 1;
  if (pthread_create(&thread, NULL, Emulate, NULL) != 0)
    {
      running = 0;
      return 0;
    }
  pthread_detach(thread);
  started = 1;
  return 1;
}

int BlueEmuRunning(void) { return running; }
uint32_t BlueEmuSerial(void) { return serial; }
void BlueEmuLock(void) { pthread_mutex_lock(&frameLock); }
void BlueEmuUnlock(void) { pthread_mutex_unlock(&frameLock); }

const uint32_t *BlueEmuScreen(int *width, int *height)
{
  if (serial == 0)
    {
      return NULL;
    }
  *width = WIDTH;
  *height = HEIGHT;
  return frame;
}

void BlueEmuMouseMove(int x, int y)
{
  Put(MoveEvent, Clamp(x, 0, WIDTH - 1), Clamp(y, 0, HEIGHT - 1));
}

void BlueEmuMouseButton(int down) { Put(ButtonEvent, down, 0); }
void BlueEmuKey(int code, int down) { Put(KeyEvent, code, down); }
void BlueEmuSetPaused(int paused) { wantPaused = paused; }

/* Blue cannot look into this guest. */
int BlueEmuWindows(BlueEmuWindow *out, int max) { (void)out; (void)max; return 0; }
const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h, uint32_t *version)
{
  (void)address; (void)w; (void)h; (void)version;
  return NULL;
}
void BlueEmuSelectWindow(uint32_t address, uint32_t layer) { (void)address; (void)layer; }
void BlueEmuOpen(const char *path) { (void)path; }
uint32_t BlueEmuClipboardSerial(void) { return 0; }
uint32_t BlueEmuClipboard(char *out, uint32_t max) { (void)out; (void)max; return 0; }
void BlueEmuSetClipboard(const char *text, uint32_t length) { (void)text; (void)length; }
int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
  (void)address; (void)out; (void)length;
  return 0;
}
