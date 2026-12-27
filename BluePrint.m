/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BluePrint.h"
#import "BlueBackends.h"
#import "BlueFiles.h"

#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/xattr.h>
#include <unistd.h>

static NSString * const BluePrintToPDFDefault = @"BluePrintToPDF";
/* What the desktop printer is called in the guest. */
static NSString * const Printer = @"Gershwin Printer";
static const unsigned long long JobMax = 512ULL << 20;

static char socketPath[sizeof(((struct sockaddr_un *)0)->sun_path)];

/* ---- Jobs, as a line printer daemon receives them (RFC 1179) ---- */

static NSString *Line(int fd)
{
  char line[512];
  size_t n = 0;

  while (n < sizeof(line) - 1 && read(fd, line + n, 1) == 1)
    {
      if (line[n] == '\n')
        {
          return [[NSString alloc] initWithBytes: line length: n
                                        encoding: NSMacOSRomanStringEncoding];
        }
      n++;
    }
  return nil;
}

static BOOL Acknowledge(int fd)
{
  return write(fd, "", 1) == 1;
}

/* Copies "length" bytes to "to" (or nowhere), then the closing zero. */
static BOOL Receive(int fd, unsigned long long length, int to)
{
  char buffer[65536];

  while (length > 0)
    {
      ssize_t n = read(fd, buffer, (size_t)MIN(length, sizeof(buffer)));

      if (n <= 0 || (to >= 0 && write(to, buffer, n) != n))
        {
          return NO;
        }
      length -= n;
    }
  return read(fd, buffer, 1) == 1;
}

/* The job's name in its control file: what the program printed. */
static NSString *Title(NSData *control)
{
  NSString *text = [[NSString alloc] initWithData: control
                                         encoding: NSMacOSRomanStringEncoding];
  NSString *name = nil;

  for (NSString *line in [text componentsSeparatedByString: @"\n"])
    {
      if ([line hasPrefix: @"J"] || (name == nil && [line hasPrefix: @"N"]))
        {
          name = [line substringFromIndex: 1];
        }
    }
  return name;
}

/* A file name for it, which neither hides it nor leaves the folder. */
static NSString *FileName(NSString *title)
{
  NSMutableString *name = [NSMutableString stringWithString: title ?: @""];

  [name replaceOccurrencesOfString: @"/" withString: @"-" options: 0
                             range: NSMakeRange(0, [name length])];
  while ([name hasPrefix: @"."])
    {
      [name deleteCharactersInRange: NSMakeRange(0, 1)];
    }
  if ([name length] > 60)
    {
      return [name substringToIndex: 60];
    }
  return [name length] ? name : @"Printout";
}

/* Runs a program of the system; its output, nil when it failed. */
static NSString *Run(NSArray *arguments)
{
  @try
    {
      NSTask *task = [[NSTask alloc] init];
      NSPipe *pipe = [NSPipe pipe];

      [task setLaunchPath: @"/usr/bin/env"];
      [task setArguments: arguments];
      [task setStandardOutput: pipe];
      [task launch];
      NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
      [task waitUntilExit];
      return [task terminationStatus] == 0
        ? [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding]
          ?: @""
        : nil;
    }
  @catch (NSException *e)
    {
      return nil;
    }
}

/* Where a printout is kept: in Documents, never over another. */
static NSString *Kept(NSString *name, NSString *extension)
{
  NSString *folder = [NSHomeDirectory()
                       stringByAppendingPathComponent: @"Documents"];
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *path;

  [files createDirectoryAtPath: folder withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  path = [folder stringByAppendingPathComponent:
           [name stringByAppendingPathExtension: extension]];
  for (int n = 2; [files fileExistsAtPath: path]; n++)
    {
      path = [folder stringByAppendingPathComponent: [NSString
        stringWithFormat: @"%@ %d.%@", name, n, extension]];
    }
  return path;
}

@interface BluePrintJob : NSObject
@end

@implementation BluePrintJob

/* A saved printout is shown, so that it is not lost sight of. */
+ (void) show: (NSArray *)pathAndWhy
{
  NSString *path = [pathAndWhy objectAtIndex: 0];
  NSWorkspace *workspace = [NSWorkspace sharedWorkspace];

  if ([pathAndWhy count] > 1)
    {
      NSRunAlertPanel(@"The document could not be printed", @"%@", @"OK", nil,
        nil, [NSString stringWithFormat: @"%@  It was saved as %@.",
               [pathAndWhy objectAtIndex: 1],
               [path stringByAbbreviatingWithTildeInPath]]);
    }
  NSString *viewer = nil, *type = nil;

  [workspace getInfoForFile: path application: &viewer type: &type];
  /* A text editor cannot show a PDF: better the file in its folder. */
  if (![[path pathExtension] isEqualToString: @"pdf"] || viewer == nil
      || [[viewer lastPathComponent] hasPrefix: @"TextEdit"]
      || ![workspace openFile: path])
    {
      [workspace selectFile: path
       inFileViewerRootedAtPath: [path stringByDeletingLastPathComponent]];
    }
}

/* "job" is the PostScript and what it is called.  On its own thread. */
+ (void) print: (NSArray *)job
{
  @autoreleasepool
    {
      NSString *source = [job objectAtIndex: 0];
      NSString *name = FileName([job objectAtIndex: 1]);
      NSFileManager *files = [NSFileManager defaultManager];
      NSString *pdf = [source stringByAppendingString: @".pdf"];
      /* The guest's PostScript is a program: keep it away from files. */
      BOOL converted = Run(@[ @"ps2pdf", @"-dSAFER", source, pdf ]) != nil;
      NSString *ready = converted ? pdf : source;
      NSString *why = nil;
      NSString *found = nil;

      if (![[NSUserDefaults standardUserDefaults]
             boolForKey: BluePrintToPDFDefault])
        {
          found = Run(@[ @"LC_ALL=C", @"lpstat", @"-d" ]);
        }
      /* "system default destination: name", or that there is none. */
      /* "found" is nil where there is no print service at all. */
      if (found != nil
          && [found rangeOfString: @"destination:"].location != NSNotFound)
        {
          if (Run(@[ @"lp", @"-t", name, @"--", ready ]) != nil)
            {
              [files removeItemAtPath: source error: NULL];
              [files removeItemAtPath: pdf error: NULL];
              return;
            }
          why = @"The print service did not accept it.";
        }

      NSString *kept = Kept(name, converted ? @"pdf" : @"ps");

      if (![files moveItemAtPath: ready toPath: kept error: NULL])
        {
          NSLog(@"Blue: the printout stays at %@", ready);
          kept = ready;
          why = @"It could not be saved in Documents.";
        }
      else
        {
          [files removeItemAtPath: source error: NULL];
          [files removeItemAtPath: pdf error: NULL];
        }
      NSLog(@"Blue: printed %@", kept);
      [self performSelectorOnMainThread: @selector(show:)
        withObject: why ? @[ kept, why ] : @[ kept ] waitUntilDone: NO];
    }
}

+ (void) serve: (NSNumber *)connection
{
  @autoreleasepool
    {
      int fd = [connection intValue];
      NSString *command = Line(fd);
      NSString *title = nil, *data = nil;
      BOOL whole = NO;

      if ([command hasPrefix: @"\002"])
        {
          Acknowledge(fd);
          for (NSString *line; (line = Line(fd)) != nil; )
            {
              NSArray *parts = [[line substringFromIndex: MIN(1,
                [line length])] componentsSeparatedByString: @" "];
              unsigned long long length
                = strtoull([[parts objectAtIndex: 0] UTF8String], NULL, 10);
              unichar kind = [line length] ? [line characterAtIndex: 0] : 0;

              /* The guest's daemon client says the first line twice. */
              if ([parts count] < 2)
                {
                  Acknowledge(fd);
                  continue;
                }
              if (kind == 2 && length < 65536)
                {
                  int pipes[2];

                  Acknowledge(fd);
                  if (pipe(pipes) != 0
                      || !Receive(fd, length, pipes[1]))
                    {
                      break;
                    }
                  close(pipes[1]);
                  title = Title([[[NSFileHandle alloc]
                    initWithFileDescriptor: pipes[0] closeOnDealloc: YES]
                      readDataToEndOfFile]);
                }
              else if (kind == 3 && length <= JobMax && data == nil)
                {
                  char path[PATH_MAX];

                  snprintf(path, sizeof(path), "%s/blue-job-XXXXXX",
                           [NSTemporaryDirectory() fileSystemRepresentation]);
                  int file = mkstemp(path);
                  if (file < 0)
                    {
                      break;
                    }
                  data = [[NSFileManager defaultManager]
                    stringWithFileSystemRepresentation: path
                                                length: strlen(path)];
                  Acknowledge(fd);
                  whole = Receive(fd, length, file);
                  close(file);
                  if (!whole)
                    {
                      break;
                    }
                }
              else
                {
                  break;
                }
              Acknowledge(fd);
            }
        }
      else if ([command hasPrefix: @"\003"] || [command hasPrefix: @"\004"])
        {
          static const char idle[] = "no entries\n";

          if (write(fd, idle, sizeof(idle) - 1) < 0)
            {
              NSLog(@"Blue: the printer's answer was not taken");
            }
        }
      close(fd);
      if (whole)
        {
          [self print: @[ data, title ?: @"" ]];
        }
      else if (data != nil)
        {
          [[NSFileManager defaultManager] removeItemAtPath: data error: NULL];
        }
    }
}

+ (void) listen: (NSNumber *)server
{
  @autoreleasepool
    {
      for (;;)
        {
          int fd = accept([server intValue], NULL, NULL);

          if (fd >= 0)
            {
              [NSThread detachNewThreadSelector: @selector(serve:)
                toTarget: self withObject: [NSNumber numberWithInt: fd]];
            }
        }
    }
}
@end

static void Forget(void)
{
  unlink(socketPath);
}

void BluePrintStart(void)
{
  const char *run = getenv("XDG_RUNTIME_DIR");
  struct sockaddr_un name;
  int server;

  memset(&name, 0, sizeof(name));
  name.sun_family = AF_UNIX;
  if (snprintf(name.sun_path, sizeof(name.sun_path), "%s/blue-print-%d",
               run && *run ? run : "/tmp", (int)getpid())
      >= (int)sizeof(name.sun_path))
    {
      return;
    }
  unlink(name.sun_path);
  server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  /* Only this user's emulator may print through Blue. */
  mode_t mask = umask(077);
  BOOL bound = server >= 0
    && bind(server, (struct sockaddr *)&name, sizeof(name)) == 0
    && listen(server, 4) == 0;
  umask(mask);
  if (!bound)
    {
      NSLog(@"Blue: printing is not available");
      return;
    }
  strcpy(socketPath, name.sun_path);
  atexit(Forget);
  setenv("BLUE_PRINT_SOCKET", socketPath, 1);
  [NSThread detachNewThreadSelector: @selector(listen:)
    toTarget: [BluePrintJob class]
    withObject: [NSNumber numberWithInt: server]];
}

/* ---- Giving the guest its printer ---- */

/* A resource fork holding "resources": @[ type, id, data ] each. */
static NSData *ResourceFork(NSArray *resources)
{
  NSMutableData *data = [NSMutableData data], *map = [NSMutableData data];
  NSMutableData *references = [NSMutableData data];
  NSUInteger count = [resources count];
  uint8_t b[16] = { 0 };

#define PUT16(to, v) { uint16_t x = NSSwapHostShortToBig(v); \
                       [to appendBytes: &x length: 2]; }
#define PUT32(to, v) { uint32_t x = NSSwapHostIntToBig(v); \
                       [to appendBytes: &x length: 4]; }
  [map appendBytes: b length: 16];
  [map appendBytes: b length: 8];
  PUT16(map, 28);
  PUT16(map, 0);                     /* name list, filled in below */
  PUT16(map, count - 1);             /* one resource of each type */
  for (NSUInteger i = 0; i < count; i++)
    {
      NSArray *r = [resources objectAtIndex: i];
      uint32_t offset = [data length];
      uint8_t three[4] = { offset >> 16, offset >> 8, offset, 0 };

      [map appendData: [[r objectAtIndex: 0]
        dataUsingEncoding: NSASCIIStringEncoding]];
      PUT16(map, 0);
      PUT16(map, 2 + 8 * count + 12 * i);
      PUT16(references, [[r objectAtIndex: 1] intValue]);
      PUT16(references, 0xffff);
      [references appendBytes: "\0" length: 1];
      [references appendBytes: three length: 3];
      [references appendBytes: b length: 4];
      PUT32(data, [[r objectAtIndex: 2] length]);
      [data appendData: [r objectAtIndex: 2]];
    }
  [map appendData: references];
  uint16_t end = NSSwapHostShortToBig([map length]);
  [map replaceBytesInRange: NSMakeRange(26, 2) withBytes: &end];

  NSMutableData *fork = [NSMutableData data];
  PUT32(fork, 256);
  PUT32(fork, 256 + [data length]);
  PUT32(fork, [data length]);
  PUT32(fork, [map length]);
  [map replaceBytesInRange: NSMakeRange(0, 16) withBytes: [fork bytes]];
  [fork increaseLengthBy: 240];
  [fork appendData: data];
  [fork appendData: map];
  return fork;
}

/* A length byte and the characters. */
static NSData *Counted(NSString *string)
{
  NSData *chars = [string dataUsingEncoding: NSMacOSRomanStringEncoding];
  uint8_t n = [chars length];
  NSMutableData *data = [NSMutableData dataWithBytes: &n length: 1];

  [data appendData: chars];
  return data;
}

/* Finder information, both where extfs looks. */
static void Describe(NSString *path, const char info[32])
{
  NSString *helpers = [[path stringByDeletingLastPathComponent]
                        stringByAppendingPathComponent: @".finf"];

  [[NSFileManager defaultManager] createDirectoryAtPath: helpers
    withIntermediateDirectories: YES attributes: nil error: NULL];
  [[NSData dataWithBytes: info length: 32] writeToFile:
    [helpers stringByAppendingPathComponent: [path lastPathComponent]]
    atomically: NO];
  setxattr([path fileSystemRepresentation], "user.com.apple.FinderInfo",
           info, 32, 0);
}

/* The desktop printer's folder: its settings.  The guest adds its own copy
   of the program that runs it. */
static BOOL MakePrinter(NSString *folder)
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *printer = [folder stringByAppendingPathComponent: Printer];
  NSString *settings = [printer
                         stringByAppendingPathComponent: @"Configuration"];
  static const char tags[] = "TAGS\000\002\000\004Q   \000\010Gershwin"
                             "TCP \000\010" "10.0.2.2TYPE\000\004=LPR";
  static const uint8_t folderInfo[32] = { 0, 0, 0, 0, 0, 0, 0, 0, 0x07, 0xe0,
    0xff, 0xff, 0xff, 0xff, 0x02, 0x07, 0, 0, 0, 0, 0xc3, 0x40, 0, 0, 0, 4 };
  static const uint8_t settingsInfo[32] = { 'd', 't', 'p', 'c',
    'd', 'c', 'd', 'c', 0x40, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0x80 };

  [files removeItemAtPath: printer error: NULL];
  if (![files createDirectoryAtPath:
          [printer stringByAppendingPathComponent: @".rsrc"]
        withIntermediateDirectories: YES attributes: nil error: NULL])
    {
      return NO;
    }

  NSMutableData *chosen = [NSMutableData dataWithData: Counted(Printer)];
  [chosen appendData: Counted(@"LaserWriter")];
  [chosen appendData: Counted(@"=LPR")];
  [chosen setLength: 104];
  [chosen appendBytes: tags length: sizeof(tags) - 1];
  [chosen setLength: 1024];

  NSMutableData *driver = [NSMutableData dataWithBytes: "nlprNLPR" length: 8];
  [driver appendData: Counted(@"LaserWriter 8")];
  [driver setLength: 40];

  NSMutableData *strings = [NSMutableData dataWithBytes: "\0\003" length: 2];
  [strings appendData: Counted(@"=LPR")];
  [strings appendData: Counted(Printer)];
  [strings appendData: Counted(@"LaserWriter")];

  NSData *fork = ResourceFork(@[
    @[ @"cnfg", @1, driver ],
    @[ @"PAPA", @-8192, chosen ],
    @[ @"PORT", @128, [NSData dataWithBytes: "\377" length: 1] ],
    @[ @"STR#", @128, strings ],
    @[ @"stop", @0, [NSData dataWithBytes: "\0\001" length: 2] ] ]);

  if (![[NSData data] writeToFile: settings atomically: NO]
      || ![fork writeToFile: [printer
             stringByAppendingPathComponent: @".rsrc/Configuration"]
                 atomically: NO])
    {
      return NO;
    }
  Describe(settings, (const char *)settingsInfo);
  Describe(printer, (const char *)folderInfo);
  return YES;
}

/* Runs an AppleScript in the guest: opens it in Script Editor, has it run
   once its window is in front, then quits Script Editor.  The script makes
   the file "done" when it has finished. */
@interface BluePrintSetup : NSObject
{
  NSString *marker, *done, *stage, *title;
  NSTimer *timer;
  int step, waited;
}
@end

static BluePrintSetup *setup;

@implementation BluePrintSetup

- (instancetype) initWithFolder: (NSString *)folder marker: (NSString *)path
                          stage: (NSString *)which
{
  if ((self = [super init]))
    {
      marker = path;
      stage = which;
      done = [folder stringByAppendingPathComponent: @"done"];
      title = @"Set Up Printing";
    }
  return self;
}

- (BOOL) startWithBody: (NSString *)body folder: (NSString *)folder
{
  NSString *script = [folder stringByAppendingPathComponent: title];
  NSString *flag = BlueFilesMacPath([folder
                     stringByAppendingPathComponent: @"done"]);
  static const char info[32] = "TEXTToyS";

  [[NSFileManager defaultManager] removeItemAtPath: done error: NULL];
  if (flag == nil)
    {
      /* The script has to reach a path there: an empty file makes one. */
      return NO;
    }
  NSString *text = [NSString stringWithFormat:
    @"-- Blue gives the environment its printer. This closes by itself.\n"
    @"%@\nset f to open for access file \"%@\" with write permission\n"
    @"close access f\n", body, flag];
  NSData *data = [[text stringByReplacingOccurrencesOfString: @"\n"
                                                  withString: @"\r"]
                   dataUsingEncoding: NSMacOSRomanStringEncoding];

  if (![data writeToFile: script atomically: NO])
    {
      return NO;
    }
  Describe(script, info);
  if (!BlueFilesOpen(script))
    {
      return NO;
    }
  timer = [NSTimer scheduledTimerWithTimeInterval: 1.0 target: self
    selector: @selector(tick:) userInfo: nil repeats: YES];
  return YES;
}

static void CommandKey(int code)
{
  blueEmu->Key(0x37, 1);
  blueEmu->Key(code, 1);
  blueEmu->Key(code, 0);
  blueEmu->Key(0x37, 0);
}

static BOOL InFront(NSString *name)
{
  BlueEmuWindow list[64];
  int n = blueEmu->Windows(list, 64);
  const char *wanted = [name cStringUsingEncoding: NSMacOSRomanStringEncoding];

  for (int i = 0; i < n; i++)
    {
      if (!list[i].floating)
        {
          return list[i].hilited && strcmp(list[i].title, wanted) == 0;
        }
    }
  return NO;
}

/* Keys are only sent when the window they are meant for is in front. */
- (void) tick: (NSTimer *)t
{
  BOOL over = NO;

  blueEmu->SetPaused(0);
  if (step == 0 && InFront(title))
    {
      CommandKey(0x0f);                 /* R: run */
      step = 1;
      waited = 0;
    }
  else if (step == 1
           && [[NSFileManager defaultManager] fileExistsAtPath: done])
    {
      CommandKey(0x0c);                 /* Q */
      step = 2;
      waited = 0;
    }
  else if (step == 2)
    {
      if ([stage isEqualToString: @"1"])
        {
          over = YES;
        }
      else if (InFront(Printer))
        {
          CommandKey(0x25);             /* L: set as default */
          step = 3;
        }
    }
  else if (step == 3)
    {
      CommandKey(0x0d);                 /* W */
      over = YES;
    }
  if (over)
    {
      [stage writeToFile: marker atomically: YES
                encoding: NSUTF8StringEncoding error: NULL];
      NSLog(@"Blue: printing set up, step %@", stage);
      [timer invalidate];
      setup = nil;
    }
  else if (++waited > 90)
    {
      NSLog(@"Blue: printing could not be set up; trying at the next start");
      [timer invalidate];
      setup = nil;
    }
}
@end

void BluePrintSetUp(NSString *folder, id<BlueBackend> backend)
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *system = BlueBackendSystem(backend);
  NSString *disk = nil;

  /* The patched network is SheepRazor's, and the steps are for system 9. */
  if (socketPath[0] == 0 || ![[backend name] isEqualToString: @"SheepRazor"]
      || ![system hasPrefix: @"9"])
    {
      return;
    }
  for (NSDictionary *item in [backend downloads])
    {
      if ([[item objectForKey: @"what"] isEqualToString: @"disk"])
        {
          disk = [folder stringByAppendingPathComponent:
                           [item objectForKey: @"file"]];
        }
    }

  struct stat st;
  if (disk == nil || stat([disk fileSystemRepresentation], &st) != 0)
    {
      return;
    }
  /* One record per disk file: a disk downloaded again starts afresh. */
  NSString *work = [folder stringByAppendingPathComponent: @"printer"];
  NSString *marker = [work stringByAppendingPathComponent:
    [NSString stringWithFormat: @"%llu", (unsigned long long)st.st_ino]];
  NSString *had = [NSString stringWithContentsOfFile: marker
    encoding: NSUTF8StringEncoding error: NULL];

  if ([had isEqualToString: @"2"]
      || ![files createDirectoryAtPath: work withIntermediateDirectories: YES
                            attributes: nil error: NULL])
    {
      return;
    }

  NSString *body;

  if (had == nil)
    {
      NSString *source = MakePrinter(work)
        ? BlueFilesMacPath([work stringByAppendingPathComponent: Printer])
        : nil;

      if (source == nil)
        {
          return;
        }
      /* These are turned off on the disk as it comes; they are loaded at the
         next start. */
      body = [NSString stringWithFormat:
        @"tell application \"Finder\"\n"
        @"  set exts to extensions folder\n"
        @"  set off to folder \"Extensions (Disabled)\" of system folder\n"
        @"  repeat with n in {\"LaserWriter 8\", \"Desktop Printer Spooler\", "
        @"\"Desktop PrintMonitor\", \"Desktop Printer Menu\"}\n"
        @"    try\n      move file (n as string) of off to exts\n"
        @"    end try\n  end repeat\n"
        @"  if not (exists item \"%@\" of desktop) then\n"
        @"    duplicate folder \"%@\" to desktop\n"
        @"    duplicate file \"Desktop Printer Spooler\" of exts to "
        @"folder \"%@\" of desktop\n"
        @"  end if\nend tell", Printer, source, Printer];
    }
  else
    {
      body = [NSString stringWithFormat:
        @"tell application \"Finder\"\n  activate\n"
        @"  open item \"%@\" of desktop\nend tell", Printer];
    }
  setup = [[BluePrintSetup alloc] initWithFolder: work marker: marker
                                           stage: had == nil ? @"1" : @"2"];
  if (![setup startWithBody: body folder: work])
    {
      NSLog(@"Blue: printing could not be set up");
      setup = nil;
    }
}
