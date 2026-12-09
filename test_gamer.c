/* test-gamer: the GAMER core on child processes this test starts itself (no game, no other app touched).
 * Checks: the never list holds, the keep list matches, a journal round trip restores a lowered app after a
 * stand-in crash, a reused PID is skipped, and an app already in background or with a non-zero nice is not
 * touched. Run: make test-gamer */
#include "gamer.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

static int fails;
#define CHECK(c, what) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); fails++; } } while (0)

static pid_t child(void) {
    pid_t c = fork();
    if (!c) { setpriority(PRIO_DARWIN_PROCESS, 0, 0); for (;;) pause(); }  /* drop any inherited background */
    usleep(20000);
    return c;
}

int main(void) {
    char journal[1024];
    snprintf(journal, sizeof journal, "%s/kiyo-gamer-test-%d", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp", (int)getpid());
    unlink(journal);
    uid_t me = getuid();

    /* Never list: system, security, Kiyo. */
    CHECK(gamer_never(1, me, "launchd", "/sbin/launchd", ""), "never: launchd (pid 1)");
    CHECK(gamer_never(500, 0, "anything", "/Applications/X.app/Contents/MacOS/X", ""), "never: root-owned");
    CHECK(gamer_never(500, me, "WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", ""), "never: WindowServer");
    CHECK(gamer_never(500, me, "XProtect", "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/XProtect", ""), "never: XProtect");
    CHECK(gamer_never(500, me, "vision-guardian", "/Users/x/.vision/bin/vision-guardian", ""), "never: VISION Guardian");
    CHECK(gamer_never(500, me, "Foo", "/Applications/Foo Antivirus.app/Contents/MacOS/Foo", ""), "never: an antivirus");
    CHECK(gamer_never(500, me, "kiyoctl", "/usr/local/bin/kiyoctl", ""), "never: kiyoctl");
    CHECK(gamer_never(500, me, "KiyoDriver", "/Applications/KiyoDriver.app/Contents/MacOS/KiyoDriver", ""), "never: Kiyo Studio");
    CHECK(gamer_never(500, me, "Helper", "/Applications/Some.app/Contents/MacOS/Helper", "com.apple.Safari"), "never: Apple-signed (com.apple.*)");
    CHECK(gamer_never(500, me, "x", "", ""), "never: unknown path");
    CHECK(!gamer_never(500, me, "Dropbox", "/Applications/Dropbox.app/Contents/MacOS/Dropbox", "com.getdropbox.dropbox"), "lowerable: Dropbox");

    /* Keep list. */
    CHECK(gamer_keep("Discord Helper (Renderer)", "/Applications/Discord.app/Contents/Frameworks/x", GAMER_DEFAULT_KEEP), "keep: Discord helper");
    CHECK(gamer_keep("obs", "/Applications/OBS.app/Contents/MacOS/obs", GAMER_DEFAULT_KEEP), "keep: OBS");
    CHECK(!gamer_keep("Dropbox", "/Applications/Dropbox.app/Contents/MacOS/Dropbox", GAMER_DEFAULT_KEEP), "not kept: Dropbox");
    CHECK(gamer_keep("Spotify", "/Applications/Spotify.app", " Slack , spotify "), "keep: edited list, spaces, any case");

    /* A runner that starts us niced (CI) gives every child nice != 0, which gamer leaves alone by design,
       and a user cannot set nice back to 0. Say so and skip the live checks instead of failing them. */
    int nice0 = getpriority(PRIO_PROCESS, 0);
    printf("self: nice %d, background %d\n", nice0, gamer_is_background(getpid()));
    if (nice0 != 0) {
        printf("skip live lowering checks: this process runs at nice %d (CI runner), so its children are never lowered\n", nice0);
        unlink(journal);
        printf(fails ? "test-gamer: %d failed\n" : "test-gamer: all passed\n", fails);
        return fails ? 1 : 0;
    }

    /* Lower, then a journal round trip after a stand-in crash. */
    pid_t a = child();
    CHECK(gamer_lower_one(a, "child-a", journal) == 1, "lower: a child is lowered");
    CHECK(gamer_is_background(a), "lower: the child runs in background");
    CHECK(access(journal, F_OK) == 0, "journal: written before the change");
    CHECK(gamer_lower_one(a, "child-a", journal) == 0, "lower: twice is a no-op");
    gamer_forget();  /* crash: the list in memory is gone */
    CHECK(gamer_replay(journal) == 1, "replay: one app restored");
    CHECK(!gamer_is_background(a), "replay: the child is back to normal");
    CHECK(access(journal, F_OK) != 0, "replay: journal deleted");

    /* A reused PID: the journal names the PID with another start time, so it is not touched. */
    setpriority(PRIO_DARWIN_PROCESS, a, PRIO_DARWIN_BG);  /* someone else made it background */
    FILE *f = fopen(journal, "w");
    fprintf(f, "%d %llu old-app\n", (int)a, (unsigned long long)(gamer_start_time(a) - 1));
    fclose(f);
    CHECK(gamer_replay(journal) == 0, "reused PID: skipped");
    CHECK(gamer_is_background(a), "reused PID: left as it was");
    setpriority(PRIO_DARWIN_PROCESS, a, 0);

    /* Already background, or nice not 0: never touched, and still so after restore. */
    pid_t b = child(), c = child();
    setpriority(PRIO_DARWIN_PROCESS, b, PRIO_DARWIN_BG);
    setpriority(PRIO_PROCESS, c, 10);
    CHECK(gamer_lower_one(b, "child-b", journal) == 0, "background app: not touched");
    CHECK(gamer_lower_one(c, "child-c", journal) == 0, "nice 10 app: not touched");
    gamer_restore_all(journal);
    CHECK(gamer_is_background(b), "background app: still background after restore");
    CHECK(getpriority(PRIO_PROCESS, c) == 10, "nice 10 app: still 10 after restore");

    /* Restore all and restore one. */
    pid_t d = child(), e = child();
    gamer_lower_one(d, "child-d", journal);
    gamer_lower_one(e, "child-e", journal);
    CHECK(gamer_count() == 2, "list: two apps lowered");
    CHECK(gamer_restore_pid(d, journal) == 1 && !gamer_is_background(d) && gamer_is_background(e), "restore one: only that app");
    CHECK(gamer_restore_all(journal) == 1 && !gamer_is_background(e), "restore all: the rest");
    CHECK(gamer_count() == 0 && access(journal, F_OK) != 0, "restore all: list empty, journal gone");

    /* Signal-safe restore. */
    gamer_lower_one(d, "child-d", journal);
    gamer_restore_all_signal();
    CHECK(!gamer_is_background(d) && access(journal, F_OK) != 0, "crash handler: restored, journal gone");

    pid_t kids[] = {a, b, c, d, e};
    for (int i = 0; i < 5; i++) kill(kids[i], SIGKILL);
    printf(fails ? "test-gamer: %d failed\n" : "test-gamer: all passed\n", fails);
    return fails ? 1 : 0;
}
