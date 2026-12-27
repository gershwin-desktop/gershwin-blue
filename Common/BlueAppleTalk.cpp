/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "BlueAppleTalk.h"

#include <fcntl.h>
#include <netinet/in.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

/* Basilisk II's. */
static const uint16_t Port = 6066;
enum { Peers = 32, Longest = 1514 };

static int tunnel = -1;
static uint8_t own[6];
static uint32_t ownHost;            /* in network byte order */
static bool talking;                /* the guest has sent AppleTalk */

/* Where each machine heard from is. */
static struct { uint8_t address[6]; struct sockaddr_in at; } peers[Peers];
static int peerCount, nextPeer;

/* DDP or AARP, as Ethernet II or as 802.3 with SNAP. */
static bool isAppleTalk(const uint8_t *p, int length)
{
  static const uint8_t ddp[8] = { 0xaa, 0xaa, 0x03, 0x08, 0x00, 0x07, 0x80, 0x9b };
  static const uint8_t aarp[8] = { 0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x80, 0xf3 };

  if (length < 14 || length > Longest)
    return false;

  unsigned type = (p[12] << 8) | p[13];

  if (type == 0x809b || type == 0x80f3)
    return true;
  return type <= 1500 && length >= 22
    && (memcmp(p + 14, ddp, 8) == 0 || memcmp(p + 14, aarp, 8) == 0);
}

/* The address broadcasts leave from; 0 without a network. */
static uint32_t localHost()
{
  struct sockaddr_in to = {}, from = {};
  socklen_t length = sizeof(from);
  int on = 1, s = socket(AF_INET, SOCK_DGRAM, 0);

  if (s < 0)
    return 0;
  to.sin_family = AF_INET;
  to.sin_port = htons(Port);
  to.sin_addr.s_addr = htonl(INADDR_BROADCAST);
  setsockopt(s, SOL_SOCKET, SO_BROADCAST, &on, sizeof(on));
  /* Sends nothing: it only picks the route. */
  if (connect(s, (struct sockaddr *)&to, sizeof(to)) != 0
      || getsockname(s, (struct sockaddr *)&from, &length) != 0)
    from.sin_addr.s_addr = 0;
  close(s);
  return from.sin_addr.s_addr;
}

static void share(int s)
{
  int on = 1;

  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on));
#ifndef __linux__
  setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &on, sizeof(on));
#endif
}

int BlueAppleTalkOpen(uint8_t address[6])
{
  struct sockaddr_in here = {};
  int on = 1;

  if (tunnel >= 0)
    close(tunnel);
  talking = false;
  peerCount = nextPeer = 0;
  tunnel = socket(AF_INET, SOCK_DGRAM, 0);
  if (tunnel < 0)
    return -1;
  here.sin_family = AF_INET;
  here.sin_port = htons(Port);

  /* Whether another emulator on this computer has the port already. */
  bool first = bind(tunnel, (struct sockaddr *)&here, sizeof(here)) == 0;

  share(tunnel);
  if (!first && bind(tunnel, (struct sockaddr *)&here, sizeof(here)) != 0)
    {
      close(tunnel);
      tunnel = -1;
      return -1;
    }
  setsockopt(tunnel, SOL_SOCKET, SO_BROADCAST, &on, sizeof(on));
  fcntl(tunnel, F_SETFL, fcntl(tunnel, F_GETFL) | O_NONBLOCK);
  fcntl(tunnel, F_SETFD, FD_CLOEXEC);

  /* "B2" and the host's address, which Basilisk II's tunnel sends to
     directly.  A second emulator, or a computer without a network, takes
     one made of the process and the time instead. */
  ownHost = localHost();
  address[0] = 'B';
  address[1] = '2';
  if (first && ownHost != 0)
    {
      memcpy(address + 2, &ownHost, 4);
    }
  else
    {
      uint32_t n = ((uint32_t)getpid() << 12) ^ (uint32_t)time(NULL) ^ ownHost;

      address[0] = 0x02;
      memcpy(address + 2, &n, 4);
    }
  memcpy(own, address, 6);
  return tunnel;
}

bool BlueAppleTalkSend(const uint8_t *frame, int length)
{
  struct sockaddr_in to = {};

  if (tunnel < 0 || !isAppleTalk(frame, length))
    return false;
  talking = true;
  to.sin_family = AF_INET;
  to.sin_port = htons(Port);
  to.sin_addr.s_addr = htonl(INADDR_BROADCAST);
  /* Straight to a machine already heard from; one on this computer shares
     the port, so only a broadcast is sure to reach it. */
  for (int i = 0; i < peerCount; i++)
    {
      if (memcmp(peers[i].address, frame, 6) == 0
          && peers[i].at.sin_addr.s_addr != ownHost)
        to = peers[i].at;
    }
  sendto(tunnel, frame, length, 0, (struct sockaddr *)&to, sizeof(to));
  return true;
}

static void remember(const uint8_t *address, const struct sockaddr_in &at)
{
  int i = 0;

  while (i < peerCount && memcmp(peers[i].address, address, 6) != 0)
    i++;
  if (i == peerCount)
    {
      if (peerCount < Peers)
        peerCount++;
      else
        i = nextPeer++ % Peers;
    }
  memcpy(peers[i].address, address, 6);
  peers[i].at = at;
}

int BlueAppleTalkReceive(uint8_t *frame, int size)
{
  while (tunnel >= 0)
    {
      struct sockaddr_in from;
      socklen_t length = sizeof(from);
      uint8_t p[Longest + 1];
      ssize_t n = recvfrom(tunnel, p, sizeof(p), 0,
                           (struct sockaddr *)&from, &length);

      if (n < 0)
        break;
      /* Until the guest speaks AppleTalk itself it is given none: it may
         not be reading yet.  Its own broadcasts come back to it. */
      if (!talking || n > size || !isAppleTalk(p, n)
          || memcmp(p + 6, own, 6) == 0
          || (!(p[0] & 1) && memcmp(p, own, 6) != 0))
        continue;
      remember(p + 6, from);
      memcpy(frame, p, n);
      return n;
    }
  return 0;
}
