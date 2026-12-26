/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Mini vMac as a library inside Blue: the calls of BlueEmu.h, and what glue.c
 * needs from the host - its thread, input, disks, screen and sound.
 */

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <alsa/asoundlib.h>

#include <deque>
#include <map>
#include <string>
#include <vector>

#include "BlueDisk.h"
#include "BlueEmu.h"
#include "blue.h"
#include "windows.h"

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t resumed = PTHREAD_COND_INITIALIZER;
static volatile int running = 0;
static volatile bool paused = false, stopping = false;
static std::string rom;

/* Guarded by "mutex". */
static std::deque<BlueInput> input;
static uint32_t wanted = 0;             /* the window to select */
static std::string wantedDisk;           /* the disk to open, in MacRoman */
static int pointerX = 0, pointerY = 0;

/* What has been published; guarded by "published". */
struct PublishedWindow
{
  BlueWindowPicture picture;
  uint32_t version;
};
static pthread_mutex_t published = PTHREAD_MUTEX_INITIALIZER;
static std::vector<uint32_t> shownScreen;
static std::vector<BlueEmuWindow> shownWindows;
static std::map<uint32_t, PublishedWindow> shownPictures;
static volatile uint32_t serial = 0;


/*
 *  Guest memory
 */

/* Held while guest memory is read from outside, and to take it away. */
static pthread_mutex_t memory = PTHREAD_MUTEX_INITIALIZER;
static bool gone = false;

/* The 68000 has 24 address lines: RAM from 0, ROM from 4 MB. */
bool BlueGuestRead(uint32_t address, void *out, uint32_t length)
{
  const uint32_t ROMBase = 0x400000;
  uint32_t size;
  const uint8_t *from;

  address &= 0x00ffffff;
  if (address >= ROMBase)
    {
      from = BlueGlueROM(&size);
      address -= ROMBase;
    }
  else
    {
      from = BlueGlueRAM(&size);
    }
  if (from == NULL || (uint64_t)address + length > size)
    return false;
  memcpy(out, from + address, length);
  return true;
}

/* No BlueEmuMemory: with 24 bit addressing the guest's handles carry flags in
   the top byte, which only a read through here takes off. */
int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
  bool ok = false;

  pthread_mutex_lock(&memory);
  if (!gone && running && serial != 0)
    ok = BlueGuestRead(address, out, length);
  pthread_mutex_unlock(&memory);
  return ok;
}


/*
 *  Disks
 */

struct Drive
{
  std::string path;
  FILE *file;                   /* an image: drive 0 and the shared folder */
  BlueDisk *disk;               /* a disk of Blue's in the others */
  uint32_t looked;
  bool image;                   /* the shared folder's */
  bool spent;                   /* ejected, until the Mac starts again */
};
static std::vector<Drive> drives;
enum { NameMax = 32 };                  /* mounted disks looked through */
static uint32_t ticks = 0;

int BlueHostDrives(void) { return (int)drives.size(); }

int BlueHostDriveOpen(int i)
{
  Drive &d = drives[i];
  struct stat st;

  if (i == 0 || d.image)
    {
      /* Drive 0 is opened when the Mac starts, or starts again. */
      if (i == 0)
        for (size_t k = 0; k < drives.size(); k++)
          drives[k].spent = false;
      if (d.spent)
        return 0;
      d.file = fopen(d.path.c_str(), "r+b");
      return d.file != NULL ? 1 : 0;
    }
  /* Looked at twice a second. */
  if (ticks - d.looked < 30 || stat(d.path.c_str(), &st) != 0)
    return 0;
  d.looked = ticks;
  d.disk = BlueDiskOpen(d.path.c_str());
  if (d.disk == NULL)
    {
      unlink(d.path.c_str());
      return 0;
    }
  return BlueDiskWritable(d.disk) ? 1 : 2;
}

int BlueHostDriveGone(int i)
{
  struct stat st;

  if (drives[i].image || ticks - drives[i].looked < 30)
    return 0;
  drives[i].looked = ticks;
  return stat(drives[i].path.c_str(), &st) != 0;
}

void BlueHostDriveClose(int i, int ejected)
{
  Drive &d = drives[i];

  if (d.file != NULL)
    {
      fflush(d.file);
      fsync(fileno(d.file));
      fclose(d.file);
      d.file = NULL;
      if (ejected)
        d.spent = true;
    }
  if (d.disk != NULL)
    {
      BlueDiskClose(d.disk);
      d.disk = NULL;
      /* What the guest ejects leaves the drive; on the way down it only
         unmounts. */
      if (ejected && !stopping)
        unlink(d.path.c_str());
    }
}

uint32_t BlueHostDriveSize(int i)
{
  Drive &d = drives[i];

  if (d.disk != NULL)
    return (uint32_t)BlueDiskSize(d.disk);
  if (d.file != NULL && fseeko(d.file, 0, SEEK_END) == 0)
    return (uint32_t)ftello(d.file);
  return 0;
}

uint32_t BlueHostDriveTransfer(int i, int write, void *buffer,
                               uint32_t offset, uint32_t length)
{
  Drive &d = drives[i];

  if (d.disk != NULL)
    return write ? BlueDiskWrite(d.disk, buffer, offset, length)
                 : BlueDiskRead(d.disk, buffer, offset, length);
  if (d.file == NULL || fseeko(d.file, offset, SEEK_SET) != 0)
    return 0;
  return write ? fwrite(buffer, 1, length, d.file)
               : fread(buffer, 1, length, d.file);
}


/*
 *  Sound, on ALSA's "default" device.  What it has no room for is dropped,
 *  so that the emulator never waits for it.
 */

void BlueHostSound(const uint8_t *samples, int n)
{
  static snd_pcm_t *pcm = NULL;
  static bool failed = false;

  if (failed)
    return;
  if (pcm == NULL)
    {
      if (snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK) < 0
          || snd_pcm_set_params(pcm, SND_PCM_FORMAT_U8, SND_PCM_ACCESS_RW_INTERLEAVED,
                                1, 22255, 1, 100000) < 0)
        {
          failed = true;
          return;
        }
    }
  const snd_pcm_sframes_t wrote = snd_pcm_writei(pcm, samples, n);
  if (wrote < 0 && wrote != -EAGAIN && snd_pcm_recover(pcm, wrote, 1) >= 0)
    snd_pcm_writei(pcm, samples, n);
}


/*
 *  Once a tick
 */

static void push(int kind, int x, int y, int down)
{
  const BlueInput in = { kind, x, y, down };

  input.push_back(in);
}

/* Without a way to call the Mac's Toolbox, a window is selected as a person
   would: by clicking where it is in the open.  A step each few ticks. */
static void select_window(void)
{
  static int step = 0, x, y, wasX, wasY;

  pthread_mutex_lock(&mutex);
  if (step == 0)
    {
      const uint32_t window = wanted;

      wanted = 0;
      if (window != 0 && BlueWindowsPoint(window, &x, &y))
        {
          wasX = pointerX;
          wasY = pointerY;
          push(BlueInputMove, x, y, 0);
          step = 1;
        }
    }
  else
    {
      step++;
      if (step == 4)
        push(BlueInputButton, 0, 0, 1);
      else if (step == 8)
        push(BlueInputButton, 0, 0, 0);
      else if (step == 12)
        {
          push(BlueInputMove, wasX, wasY, 0);
          step = 0;
        }
    }
  pthread_mutex_unlock(&mutex);
}

/* Where the Finder puts the icon of this disk: down the right edge, in the
   order the disks were mounted.  False when it is not the Finder in front,
   there is no such disk, or a window is there. */
static bool disk_point(const std::string &name, int *x, int *y)
{
  uint8_t p[44];
  uint32_t at;

  if (!BlueGuestRead(0x910, p, 7) || memcmp(p, "\006Finder", 7) != 0
      || !BlueGuestRead(0x358, p, 4))
    return false;
  at = ((p[1] << 16) | (p[2] << 8) | p[3]);
  for (int i = 0; at != 0 && i < NameMax; i++)
    {
      uint8_t vcb[72];

      if (!BlueGuestRead(at, vcb, sizeof(vcb)))
        break;
      if (vcb[44] == name.size() && name.size() < 28
          && memcmp(vcb + 45, name.data(), name.size()) == 0)
        {
          *x = BlueScreenWidth - 40;
          *y = 44 + 64 * i;
          return *y < BlueScreenHeight - 80 && !BlueWindowsAt(*x, *y);
        }
      at = ((vcb[1] << 16) | (vcb[2] << 8) | vcb[3]);
    }
  return false;
}

/* The same way, a disk is opened by double clicking its icon. */
static void open_disk(void)
{
  static int step = 0, x, y, wasX, wasY;

  pthread_mutex_lock(&mutex);
  if (step == 0)
    {
      if (!wantedDisk.empty() && disk_point(wantedDisk, &x, &y))
        {
          wasX = pointerX;
          wasY = pointerY;
          push(BlueInputMove, x, y, 0);
          step = 1;
        }
      wantedDisk.clear();
    }
  else
    {
      step++;
      if (step == 4 || step == 10)
        push(BlueInputButton, 0, 0, 1);
      else if (step == 7 || step == 13)
        push(BlueInputButton, 0, 0, 0);
      else if (step == 17)
        {
          push(BlueInputMove, wasX, wasY, 0);
          step = 0;
        }
    }
  pthread_mutex_unlock(&mutex);
}

void BlueHostTick(void)
{
  ticks++;
  /* Blue shows the host's pointer. */
  BlueGlueForgetCursor();
  select_window();
  open_disk();
}

int BlueHostInput(BlueInput *out)
{
  bool any;

  pthread_mutex_lock(&mutex);
  any = !input.empty();
  if (any)
    {
      *out = input.front();
      input.pop_front();
    }
  pthread_mutex_unlock(&mutex);
  return any;
}

void BlueHostFrame(const uint8_t *bits)
{
  const int w = BlueScreenWidth, h = BlueScreenHeight;
  static std::vector<uint32_t> canvas;
  std::vector<BlueWindowPicture> pictures;

  canvas.resize((size_t)w * h);
  for (int y = 0; y < h; y++)
    for (int x = 0; x < w; x++)
      canvas[(size_t)y * w + x] = bits[y * (w / 8) + x / 8] & (0x80 >> (x & 7))
                                  ? 0xff000000 : 0xffffffff;
  BlueWindowsRead(&canvas[0], w, h, pictures);

  pthread_mutex_lock(&published);
  shownScreen = canvas;
  shownWindows.clear();
  std::map<uint32_t, PublishedWindow> next;
  for (size_t i = 0; i < pictures.size(); i++)
    {
      BlueWindowPicture &p = pictures[i];
      PublishedWindow &out = next[p.info.address];
      const std::map<uint32_t, PublishedWindow>::iterator was = shownPictures.find(p.info.address);

      if (was != shownPictures.end())
        out = was->second;
      if (p.w != out.picture.w || p.pixels != out.picture.pixels)
        {
          out.picture.pixels.swap(p.pixels);
          out.picture.w = p.w;
          out.picture.h = p.h;
          out.version++;
        }
      out.picture.info = p.info;
      shownWindows.push_back(p.info);
    }
  shownPictures.swap(next);
  serial++;
  pthread_mutex_unlock(&published);
}

void BlueHostPausePoint(void)
{
  pthread_mutex_lock(&mutex);
  while (paused && !stopping)
    pthread_cond_wait(&resumed, &mutex);
  pthread_mutex_unlock(&mutex);
}


/*
 *  The interface to Blue
 */

static void *emulator(void *)
{
  BlueGlueRun(rom.c_str());
  /* The guest unmounts its disks itself when it shuts down. */
  stopping = true;
  for (size_t i = 0; i < drives.size(); i++)
    BlueHostDriveClose((int)i, 0);
  pthread_mutex_lock(&memory);
  gone = true;
  running = 0;
  pthread_mutex_unlock(&memory);
  return NULL;
}

/* The folder's "prefs": "rom <file>", "screen <w> <h>" and a "disk <file>"
   for each drive, the one to start from first. */
int BlueEmuStart(const char *vmdir)
{
  static bool started = false;
  pthread_t thread;
  char line[4096];

  /* The emulator's globals allow one run per process. */
  if (started)
    return running;
  started = true;

  FILE *prefs = fopen((std::string(vmdir) + "/prefs").c_str(), "r");
  if (prefs == NULL)
    return 0;
  while (fgets(line, sizeof(line), prefs) != NULL)
    {
      int w, h;

      line[strcspn(line, "\n")] = 0;
      if (strncmp(line, "rom ", 4) == 0)
        rom = line + 4;
      else if (strncmp(line, "disk ", 5) == 0)
        {
          const Drive d = { line + 5, NULL, NULL, 0, false, false };

          drives.push_back(d);
        }
      else if (strncmp(line, "shared ", 7) == 0)
        {
          const Drive d = { line + 7, NULL, NULL, 0, true, false };

          drives.push_back(d);
        }
      else if (sscanf(line, "screen %d %d", &w, &h) == 2)
        {
          /* Rows of whole 32 pixel words, and no more than the 256 KB of
             video memory a Mac Plus can be given. */
          BlueScreenWidth = (w < 512 ? 512 : w > 4096 ? 4096 : w) & ~31;
          BlueScreenHeight = h < 342 ? 342 : h;
          if (BlueScreenWidth / 8 * BlueScreenHeight > 0x40000)
            BlueScreenHeight = 0x40000 / (BlueScreenWidth / 8);
        }
    }
  fclose(prefs);
  if (drives.empty())
    return 0;

  running = 1;
  if (pthread_create(&thread, NULL, emulator, NULL) != 0)
    running = 0;
  else
    pthread_detach(thread);
  return running;
}

int BlueEmuRunning(void) { return running; }
uint32_t BlueEmuSerial(void) { return serial; }
void BlueEmuLock(void) { pthread_mutex_lock(&published); }
void BlueEmuUnlock(void) { pthread_mutex_unlock(&published); }

const uint32_t *BlueEmuScreen(int *width, int *height)
{
  if (shownScreen.empty())
    return NULL;
  *width = BlueScreenWidth;
  *height = BlueScreenHeight;
  return &shownScreen[0];
}

int BlueEmuWindows(BlueEmuWindow *out, int max)
{
  const int n = (int)shownWindows.size() < max ? (int)shownWindows.size() : max;

  for (int i = 0; i < n; i++)
    out[i] = shownWindows[i];
  return n;
}

const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h, uint32_t *version)
{
  std::map<uint32_t, PublishedWindow>::iterator it = shownPictures.find(address);

  if (it == shownPictures.end() || it->second.picture.pixels.empty())
    return NULL;
  *w = it->second.picture.w;
  *h = it->second.picture.h;
  *version = it->second.version;
  return &it->second.picture.pixels[0];
}

void BlueEmuMouseMove(int x, int y)
{
  pthread_mutex_lock(&mutex);
  pointerX = x < 0 ? 0 : x >= BlueScreenWidth ? BlueScreenWidth - 1 : x;
  pointerY = y < 0 ? 0 : y >= BlueScreenHeight ? BlueScreenHeight - 1 : y;
  if (running)
    push(BlueInputMove, pointerX, pointerY, 0);
  pthread_mutex_unlock(&mutex);
}

void BlueEmuMouseButton(int down)
{
  pthread_mutex_lock(&mutex);
  if (running)
    push(BlueInputButton, 0, 0, down);
  pthread_mutex_unlock(&mutex);
}

void BlueEmuKey(int code, int down)
{
  /* A Mac Plus keyboard has one Shift, Option and Control. */
  if (code == 0x3c)
    code = 0x38;
  else if (code == 0x3d)
    code = 0x3a;
  else if (code == 0x3e)
    code = 0x3b;
  else if (code == 0x36)
    code = 0x37;
  pthread_mutex_lock(&mutex);
  if (running)
    push(BlueInputKey, code, 0, down);
  pthread_mutex_unlock(&mutex);
}

void BlueEmuSelectWindow(uint32_t address, uint32_t)
{
  pthread_mutex_lock(&mutex);
  wanted = address;
  pthread_mutex_unlock(&mutex);
}

/* Only whole disks, "Name:", can be opened. */
void BlueEmuOpen(const char *macPath)
{
  const char *colon = strchr(macPath, ':');

  if (colon == NULL || colon[1] != 0)
    return;
  pthread_mutex_lock(&mutex);
  wantedDisk.assign(macPath, colon - macPath);
  pthread_mutex_unlock(&mutex);
}

/* The scrap the guest's programs share: ScrapCount changes with each new
   one, ScrapState is positive while it is in memory, and it holds entries of
   a type, a length and that much data. */
uint32_t BlueEmuClipboardSerial(void)
{
  uint8_t p[2];

  return BlueEmuPeek(0x0968, p, 2) ? (p[0] << 8) | p[1] : 0;
}

static uint32_t long_at(const uint8_t *p)
{
  return ((uint32_t)p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
}

uint32_t BlueEmuClipboard(char *out, uint32_t max)
{
  uint8_t size[4], handle[4], state[2], master[4];

  if (!BlueEmuPeek(0x0960, size, 4) || !BlueEmuPeek(0x0964, handle, 4)
      || !BlueEmuPeek(0x096a, state, 2) || (int16_t)((state[0] << 8) | state[1]) <= 0
      || !BlueEmuPeek(long_at(handle) & 0x00ffffff, master, 4))
    return 0;

  const uint32_t end = long_at(size);
  uint32_t at = long_at(master) & 0x00ffffff;

  for (uint32_t done = 0; done + 8 <= end && end < 0x100000;)
    {
      uint8_t entry[8];

      if (!BlueEmuPeek(at + done, entry, 8))
        break;
      uint32_t length = long_at(entry + 4);
      if (length > end - done - 8)
        break;
      if (memcmp(entry, "TEXT", 4) == 0)
        {
          if (length > max)
            length = max;
          return BlueEmuPeek(at + done + 8, out, length) ? length : 0;
        }
      done += 8 + ((length + 1) & ~1);
    }
  return 0;
}

/* Putting text there takes a call into the guest, which there is no way to
   make from outside. */
void BlueEmuSetClipboard(const char *, uint32_t)
{
}

void BlueEmuSetPaused(int pause)
{
  pthread_mutex_lock(&mutex);
  paused = pause != 0;
  if (!paused)
    pthread_cond_broadcast(&resumed);
  pthread_mutex_unlock(&mutex);
}
