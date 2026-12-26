/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueKeyboard.h"
#import "BlueGuestMenus.h"
#import "BlueBackends.h"
#import "BlueTyping.h"

#include <X11/XKBlib.h>
#include <X11/keysym.h>

/*
 * BlueEmuKey takes what a Mac keyboard sends over ADB.  These are the Mac's
 * virtual key codes except for Control (0x36 for 0x3B) and the arrows (0x3B-0x3E for 0x7B-0x7E).
 * Both Shift, Option and Control keys send the left one's code.
 *
 * In GNUstep's X11 back end -[NSEvent keyCode] is the X keycode.  Which keys
 * are Command, Option and Control is set by the GS*Key defaults (Command is
 * the left Alt key and Option the right one unless changed).
 */
enum
{
  macControl = 0x36, macCommand = 0x37, macShift = 0x38,
  macCapsLock = 0x39, macOption = 0x3a
};

/* Keys whose meaning does not depend on the layout. */
static const struct { KeySym sym; int code; } specialKeys[] = {
  { XK_Return, 0x24 }, { XK_Tab, 0x30 }, { XK_ISO_Left_Tab, 0x30 },
  { XK_space, 0x31 }, { XK_BackSpace, 0x33 }, { XK_Escape, 0x35 },
  { XK_Left, 0x3b }, { XK_Right, 0x3c }, { XK_Down, 0x3d }, { XK_Up, 0x3e },
  { XK_Insert, 0x72 }, { XK_Help, 0x72 }, { XK_Home, 0x73 },
  { XK_Page_Up, 0x74 }, { XK_Delete, 0x75 }, { XK_End, 0x77 },
  { XK_Page_Down, 0x79 },
  { XK_F1, 0x7a }, { XK_F2, 0x78 }, { XK_F3, 0x63 }, { XK_F4, 0x76 },
  { XK_F5, 0x60 }, { XK_F6, 0x61 }, { XK_F7, 0x62 }, { XK_F8, 0x64 },
  { XK_F9, 0x65 }, { XK_F10, 0x6d }, { XK_F11, 0x67 }, { XK_F12, 0x6f },
  { XK_F13, 0x69 }, { XK_F14, 0x6b }, { XK_F15, 0x71 },
  { XK_Print, 0x69 }, { XK_Scroll_Lock, 0x6b }, { XK_Pause, 0x71 },
  /* The keypad, with Num Lock off and on. */
  { XK_KP_Insert, 0x52 }, { XK_KP_0, 0x52 }, { XK_KP_End, 0x53 },
  { XK_KP_1, 0x53 }, { XK_KP_Down, 0x54 }, { XK_KP_2, 0x54 },
  { XK_KP_Next, 0x55 }, { XK_KP_3, 0x55 }, { XK_KP_Left, 0x56 },
  { XK_KP_4, 0x56 }, { XK_KP_Begin, 0x57 }, { XK_KP_5, 0x57 },
  { XK_KP_Right, 0x58 }, { XK_KP_6, 0x58 }, { XK_KP_Home, 0x59 },
  { XK_KP_7, 0x59 }, { XK_KP_Up, 0x5b }, { XK_KP_8, 0x5b },
  { XK_KP_Prior, 0x5c }, { XK_KP_9, 0x5c }, { XK_KP_Delete, 0x41 },
  { XK_KP_Decimal, 0x41 }, { XK_KP_Separator, 0x41 },
  { XK_KP_Multiply, 0x43 }, { XK_KP_Add, 0x45 }, { XK_Num_Lock, 0x47 },
  { XK_KP_Divide, 0x4b }, { XK_KP_Enter, 0x4c }, { XK_KP_Subtract, 0x4e },
  { XK_KP_Equal, 0x51 },
};

/*
 * The character keys of a US keyboard: the XKB name of the key's place, the
 * character there, and the Mac code of that place.
 */
static const struct { const char *name; char ch; int code; } charKeys[] = {
  { "TLDE", '`', 0x32 }, { "AE01", '1', 0x12 }, { "AE02", '2', 0x13 },
  { "AE03", '3', 0x14 }, { "AE04", '4', 0x15 }, { "AE05", '5', 0x17 },
  { "AE06", '6', 0x16 }, { "AE07", '7', 0x1a }, { "AE08", '8', 0x1c },
  { "AE09", '9', 0x19 }, { "AE10", '0', 0x1d }, { "AE11", '-', 0x1b },
  { "AE12", '=', 0x18 }, { "AD01", 'q', 0x0c }, { "AD02", 'w', 0x0d },
  { "AD03", 'e', 0x0e }, { "AD04", 'r', 0x0f }, { "AD05", 't', 0x11 },
  { "AD06", 'y', 0x10 }, { "AD07", 'u', 0x20 }, { "AD08", 'i', 0x22 },
  { "AD09", 'o', 0x1f }, { "AD10", 'p', 0x23 }, { "AD11", '[', 0x21 },
  { "AD12", ']', 0x1e }, { "BKSL", '\\', 0x2a }, { "AC01", 'a', 0x00 },
  { "AC02", 's', 0x01 }, { "AC03", 'd', 0x02 }, { "AC04", 'f', 0x03 },
  { "AC05", 'g', 0x05 }, { "AC06", 'h', 0x04 }, { "AC07", 'j', 0x26 },
  { "AC08", 'k', 0x28 }, { "AC09", 'l', 0x25 }, { "AC10", ';', 0x29 },
  { "AC11", '\'', 0x27 }, { "LSGT", 0, 0x0a }, { "AB01", 'z', 0x06 },
  { "AB02", 'x', 0x07 }, { "AB03", 'c', 0x08 }, { "AB04", 'v', 0x09 },
  { "AB05", 'b', 0x0b }, { "AB06", 'n', 0x2d }, { "AB07", 'm', 0x2e },
  { "AB08", ',', 0x2b }, { "AB09", '.', 0x2f }, { "AB10", '/', 0x2c },
};

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

static Display *display;
static XkbDescPtr keyboard;
/* The Mac code each X keycode holds down, plus one; 0 when it is up. */
static int held[256];
static int capsDown;
/* Shift and Option in the Mac are not as held on the host, for a character. */
static BOOL altered;
/* The accent of a dead key, waiting for its letter. */
static unichar accent;

static KeySym DefaultKeysym(NSString *name, KeySym fallback)
{
  NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey: name];
  KeySym sym = s ? XStringToKeysym([s UTF8String]) : NoSymbol;

  return sym != NoSymbol ? sym : fallback;
}

/* The Mac modifier for a key the GS*Key defaults name (and Shift), or -1.
   libs-back reports these as changes of flags. */
static int ConfiguredCode(KeySym sym)
{
  KeySym option = DefaultKeysym(@"GSFirstAlternateKey", XK_Alt_R);

  if (XKeysymToKeycode(display, option) == 0)
    {
      option = XK_Mode_switch;
    }
  if (sym == NoSymbol)
    {
      return -1;
    }
  if (sym == XK_Shift_L || sym == XK_Shift_R)
    {
      return macShift;
    }
  if (sym == DefaultKeysym(@"GSFirstControlKey", XK_Control_L)
      || sym == DefaultKeysym(@"GSSecondControlKey", XK_Control_R))
    {
      return macControl;
    }
  if (sym == DefaultKeysym(@"GSFirstCommandKey", XK_Alt_L)
      || sym == DefaultKeysym(@"GSSecondCommandKey", NoSymbol))
    {
      return macCommand;
    }
  if (sym == option || sym == DefaultKeysym(@"GSSecondAlternateKey", NoSymbol))
    {
      return macOption;
    }
  return -1;
}

/* Modifier keys that the defaults say nothing about. */
static int OtherModifierCode(KeySym sym)
{
  switch (sym)
    {
      case XK_ISO_Level3_Shift:
      case XK_Mode_switch:
        return macOption;
      /* A Mac keyboard's Command keys say Super. */
      case XK_Super_L:
      case XK_Super_R:
      case XK_Meta_L:
      case XK_Meta_R:
        return macCommand;
      case XK_Control_L:
      case XK_Control_R:
        return macControl;
      default:
        return -1;
    }
}

/*
 * The Mac code for a key.  Mac OS applies its own (US) layout, so a key that
 * types a US character in the host's layout is sent as the key that types it
 * there; the digit row and everything else go by their place.
 */
static int MacCode(KeyCode keycode, KeySym sym)
{
  char name[XkbKeyNameLength + 1] = "";
  int place = -1;

  for (unsigned i = 0; i < COUNT(specialKeys); i++)
    {
      if (specialKeys[i].sym == sym)
        {
          return specialKeys[i].code;
        }
    }
  if (keyboard && keyboard->names && keyboard->names->keys
      && keycode >= keyboard->min_key_code && keycode <= keyboard->max_key_code)
    {
      memcpy(name, keyboard->names->keys[keycode].name, XkbKeyNameLength);
    }
  for (unsigned i = 0; i < COUNT(charKeys); i++)
    {
      if (strcmp(charKeys[i].name, name) == 0)
        {
          place = charKeys[i].code;
        }
    }
  if (strncmp(name, "AE", 2) == 0 && atoi(name + 2) <= 10)
    {
      return place;
    }
  for (unsigned i = 0; i < COUNT(charKeys); i++)
    {
      if (charKeys[i].ch && (KeySym)charKeys[i].ch == sym)
        {
          return charKeys[i].code;
        }
    }
  return place;
}

/* Sets what one X key holds down in the Mac.  Two keys may stand for the
   same Mac key, which stays down until both are up. */
static void Hold(unsigned keycode, int code, BOOL down)
{
  int was = held[keycode] - 1, others = 0;

  if (down == (was >= 0))
    {
      return;   /* Mac OS repeats held keys itself. */
    }
  if (!down)
    {
      code = was;
    }
  held[keycode] = 0;
  for (int i = 0; i < 256; i++)
    {
      others += held[i] == code + 1;
    }
  held[keycode] = down ? code + 1 : 0;
  if (others == 0)
    {
      blueEmu->Key(code, down);
      BlueGuestMenusStale();
    }
}

/* Mac OS holds Caps Lock down for as long as it is on. */
static void FollowCapsLock(void)
{
  XkbStateRec state;

  if (XkbGetState(display, XkbUseCoreKbd, &state) == Success)
    {
      int on = (state.locked_mods & LockMask) != 0;

      if (on != capsDown)
        {
          capsDown = on;
          blueEmu->Key(macCapsLock, on);
        }
    }
}

static BOOL Down(int code)
{
  for (int i = 0; i < 256; i++)
    {
      if (held[i] == code + 1)
        {
          return YES;
        }
    }
  return NO;
}

/* Shift and Option as they are on the host again. */
static void Restore(void)
{
  if (altered)
    {
      altered = NO;
      blueEmu->Key(macShift, Down(macShift));
      blueEmu->Key(macOption, Down(macOption));
    }
}

/* The combining mark of a dead key, and what it types by itself. */
static unichar DeadMark(KeySym sym, uint32_t *alone)
{
  static const struct { KeySym sym; unichar mark; uint32_t alone; } dead[] = {
    { XK_dead_grave, 0x0300, '`' }, { XK_dead_acute, 0x0301, '\'' },
    { XK_dead_circumflex, 0x0302, '^' }, { XK_dead_tilde, 0x0303, '~' },
    { XK_dead_diaeresis, 0x0308, '"' },
  };

  for (unsigned i = 0; i < COUNT(dead); i++)
    {
      if (dead[i].sym == sym || dead[i].mark == sym)
        {
          if (alone)
            {
              *alone = dead[i].alone;
            }
          return dead[i].mark;
        }
    }
  return 0;
}

static uint32_t Character(KeySym sym)
{
  if ((sym >= 0x20 && sym <= 0x7e) || (sym >= 0xa0 && sym <= 0xff))
    {
      return sym;
    }
  if (sym == XK_EuroSign)
    {
      return 0x20ac;
    }
  return (sym & 0xff000000) == 0x01000000 ? sym & 0xffffff : 0;
}

/* Presses the Mac's keys for "c" as the key "keycode". */
static BOOL Stroke(unsigned keycode, uint32_t c)
{
  BlueStroke s;

  if (!BlueStrokeFor(c, &s))
    {
      return NO;
    }
  altered = YES;
  if (s.dead >= 0)
    {
      blueEmu->Key(macShift, 0);
      blueEmu->Key(macOption, 1);
      blueEmu->Key(s.dead, 1);
      blueEmu->Key(s.dead, 0);
    }
  blueEmu->Key(macShift, s.shift);
  blueEmu->Key(macOption, s.option);
  Hold(keycode, s.code, YES);
  return YES;
}

/*
 * A key going down that types a character: in the Mac, that character.  NO
 * when the key at its place with the modifiers held already types it, or when
 * it types none.
 */
static BOOL Type(unsigned keycode, int code, const XkbStateRec *state)
{
  unsigned consumed = 0;
  KeySym sym = NoSymbol;

  if (Down(macCommand) || Down(macControl)
      || !XkbLookupKeySym(display, keycode,
                          XkbBuildCoreState(state->mods, state->group),
                          &consumed, &sym))
    {
      return NO;
    }
  uint32_t alone = 0, c = Character(sym);
  unichar mark = DeadMark(sym, NULL);

  if (mark && !accent)
    {
      accent = mark;
      return YES;
    }
  if (accent)
    {
      unichar waiting = accent;

      accent = 0;
      DeadMark(waiting, &alone);
      /* The same dead key twice, or then a space: the accent itself. */
      if (mark == waiting || c == ' ')
        {
          return Stroke(keycode, alone);
        }
      if (c > 0 && c < 0x10000)
        {
          unichar pair[2] = { c, waiting };
          NSString *one = [[NSString stringWithCharacters: pair length: 2]
                            precomposedStringWithCanonicalMapping];

          if ([one length] == 1 && Stroke(keycode, [one characterAtIndex: 0]))
            {
              return YES;
            }
        }
    }
  if (c == 0)
    {
      return NO;
    }
  /* With Option held and the host's layout making nothing of it, it is meant
     for the Mac. */
  if (Down(macOption) && !(consumed & Mod5Mask))
    {
      return NO;
    }
  BlueStroke s;

  if (!Down(macOption) && BlueStrokeFor(c, &s) && s.dead < 0 && !s.option
      && s.code == code
      && (s.shift == Down(macShift) || (capsDown && c < 0x80 && isalpha(c))))
    {
      return NO;
    }
  return Stroke(keycode, c);
}

void BlueKeyboardReleaseAll(void)
{
  accent = 0;
  for (int i = 0; i < 256; i++)
    {
      if (held[i])
        {
          Hold(i, 0, NO);
        }
    }
  if (capsDown)
    {
      capsDown = 0;
      blueEmu->Key(macCapsLock, 0);
    }
}

static void Start(void)
{
  display = XOpenDisplay(NULL);
  if (display == NULL)
    {
      return;
    }
  keyboard = XkbGetMap(display, 0, XkbUseCoreKbd);
  if (keyboard)
    {
      XkbGetNames(display, XkbKeyNamesMask, keyboard);
    }
  [[NSNotificationCenter defaultCenter]
    addObserverForName: NSApplicationDidResignActiveNotification
                object: nil
                 queue: nil
            usingBlock: ^(NSNotification *n) { BlueKeyboardReleaseAll(); }];
}

void BlueKeyboardEvent(NSEvent *event)
{
  NSEventType type = [event type];
  unsigned keycode = [event keyCode];
  XkbStateRec state = { 0 };
  KeySym sym;
  int modifier, code;

  if (type != NSKeyDown && type != NSKeyUp && type != NSFlagsChanged)
    {
      return;
    }
  if (display == NULL)
    {
      Start();
    }
  /* A character the input method composed, from a dead key say, comes as
     no key at all. */
  if (display != NULL && type == NSKeyDown && keycode < 8
      && [[event characters] length] == 1)
    {
      Restore();
      /* A code no key of the host's has holds it, and lets it go. */
      if (Stroke(0, [[event characters] characterAtIndex: 0]))
        {
          Hold(0, 0, NO);
          Restore();
        }
      return;
    }
  if (display == NULL || keycode < 8 || keycode > 255)
    {
      return;
    }
  XkbGetState(display, XkbUseCoreKbd, &state);
  sym = XkbKeycodeToKeysym(display, keycode, state.group, 0);
  if (sym == NoSymbol)
    {
      sym = XkbKeycodeToKeysym(display, keycode, 0, 0);
    }

  FollowCapsLock();
  if (sym == XK_Caps_Lock)
    {
      return;
    }
  modifier = ConfiguredCode(sym);
  /* A key libs-back takes for Help (the left Super key, unless changed) comes
     both as a key down or up and as a change of flags: one is enough. */
  if (modifier < 0 && type == NSFlagsChanged
      && (sym == DefaultKeysym(@"GSFirstHelpKey", XK_Help)
          || sym == DefaultKeysym(@"GSSecondHelpKey", XK_Super_L)))
    {
      return;
    }
  if (modifier < 0)
    {
      modifier = OtherModifierCode(sym);
    }
  code = modifier >= 0 ? modifier : MacCode(keycode, sym);
  if (code < 0)
    {
      return;
    }
  if (type != NSFlagsChanged)
    {
      Restore();
      if (type == NSKeyUp || modifier >= 0 || !Type(keycode, code, &state))
        {
          Hold(keycode, code, type == NSKeyDown);
        }
      return;
    }

  /* A change of flags does not say which way the key went.  With its flag
     gone it went up; otherwise it is the opposite of what it was (the other
     Shift key, say, may still be holding the flag). */
  NSUInteger flag = modifier == macShift ? NSShiftKeyMask
    : modifier == macControl ? NSControlKeyMask
    : modifier == macCommand ? NSCommandKeyMask
    : modifier == macOption ? NSAlternateKeyMask : 0;

  Hold(keycode, code,
       held[keycode] == 0 && (flag == 0 || ([event modifierFlags] & flag) != 0));
}
