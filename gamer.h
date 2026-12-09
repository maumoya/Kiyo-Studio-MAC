/* GAMER for Kiyo Studio (Mac): while a game runs, lower your other background apps to macOS background
 * priority (PRIO_DARWIN_BG, as `taskpolicy -b`: lower CPU, disk and network priority) and put every one back
 * when the game ends. Plain C, shared by the app (bridging header), kiyoctl and test_gamer.c. See docs/GAMER-PLAN.md.
 *
 * Never needs root, never stops, suspends or kills a process, and never raises one. A journal line is written
 * before every change, so a crash can be undone on the next start (`kiyoctl gamer restore`). */
#ifndef KIYO_GAMER_H
#define KIYO_GAMER_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

#define GAMER_MAX 1024          /* apps lowered at once, at most */
#define GAMER_JOURNAL ".kiyo-gamer-journal"
#define GAMER_STATE ".kiyo-gamer"           /* "on" or "off": the switch, shared with kiyoctl */
#define GAMER_STATUS ".kiyo-gamer-status"   /* what the app is doing now, for `kiyoctl gamer status` */
#define GAMER_NOTE "io.github.kiyoctl.gamer" /* distributed notification: the switch file changed */

/* Keep list shipped by default (case-insensitive, matched in the app name or path; comma separated). */
#define GAMER_DEFAULT_KEEP "OBS,Streamlabs,Discord,TeamSpeak,Teams,zoom.us,Steam,Medal,Voicemeeter,remoting"

/* ~/<name> into buf. */
void gamer_home_path(char *buf, size_t n, const char *name);

/* 1 when this process may never be lowered: system (pid 0/1, root, system paths, WindowServer...),
 * security (Guardian, XProtect, anything named guard, defender, antivirus or edr) or Kiyo itself.
 * `ident` is the code-signing identifier ("" if unknown). Pure: no system calls. */
int gamer_never(pid_t pid, uid_t uid, const char *name, const char *path, const char *ident);

/* 1 when `name` or `path` contains any entry of the comma-separated `keep` list (case-insensitive). */
int gamer_keep(const char *name, const char *path, const char *keep);

/* Start time (microseconds since 1970) of a running process, 0 if gone. With the start time a reused PID
 * never matches a journal line. */
uint64_t gamer_start_time(pid_t pid);

/* 1 if the process is in macOS background priority now (PRIO_DARWIN_BG set by anyone). */
int gamer_is_background(pid_t pid);

/* Lower one process, after writing its journal line. Skips it (returns 0) if it is already in background
 * or its nice value is not 0 (raised or lowered by someone else: never touched). 1 = lowered. */
int gamer_lower_one(pid_t pid, const char *name, const char *journal);

/* One sweep: lower every process you own in your session that is not the game (or its children), not the
 * front app, not Kiyo (`self`) and not on the never or keep list. Already-lowered apps are skipped, so a
 * rescan only adds new apps. Returns how many were lowered in this sweep. */
int gamer_sweep(pid_t game, pid_t front, pid_t self, const char *keep, const char *journal);

/* Put one lowered process back now (the app you switched to). 1 if it was on the list. */
int gamer_restore_pid(pid_t pid, const char *journal);

/* Put every lowered process back, then delete the journal. Returns how many were restored. */
int gamer_restore_all(const char *journal);

/* Async-signal-safe restore for a crash handler: setpriority and unlink only. */
void gamer_restore_all_signal(void);

/* Replay a journal left by an earlier run (crash, kill): restore each line whose PID *and* start time still
 * match, then delete it. Returns how many processes were restored. */
int gamer_replay(const char *journal);

/* Forget the in-memory list without restoring (tests use it to stand in for a crash). */
void gamer_forget(void);

int gamer_count(void);               /* apps lowered now */
const char *gamer_name(int i);       /* name of lowered app i */
pid_t gamer_pid(int i);
int gamer_sweeps(void);              /* sweeps run since the last restore */
double gamer_last_ms(void);          /* time of the last sweep, ms */
double gamer_max_ms(void);           /* slowest sweep, ms */

#ifdef __cplusplus
}
#endif
#endif
