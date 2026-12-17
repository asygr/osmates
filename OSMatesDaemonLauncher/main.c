// The program at osmatesd's path before its bundle: launchd starts it for an agent that an earlier build registered,
// until the app registers the agent again, and it runs osmatesd's program in the bundle beside it with the same
// arguments and environment (ADR-0260 point 21). Its own file, not the working directory or the environment, says where.
#include <errno.h>
#include <libproc.h>
#include <stdio.h>
#include <string.h>
#include <sysexits.h>
#include <unistd.h>

int
main(int argc, char **argv)
{
    (void)argc;
    char own[PROC_PIDPATHINFO_MAXSIZE], path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(getpid(), own, sizeof(own)) <= 0) {
        fprintf(stderr, "osmatesd: cannot read the path of its own program: %s\n", strerror(errno));
        return EX_OSERR;
    }
    char *name = strrchr(own, '/');
    if (name)
        *name = '\0';
    int length = snprintf(path, sizeof(path), "%s/osmatesd.app/Contents/MacOS/osmatesd", own);
    if (!name || length < 0 || (size_t)length >= sizeof(path)) {
        fprintf(stderr, "osmatesd: no path for osmatesd.app beside %s\n", own);
        return EX_SOFTWARE;
    }
    execv(path, argv);
    fprintf(stderr, "osmatesd: cannot run %s: %s. This program only starts osmatesd.app's beside it; install OSMates "
                    "again.\n",
        path, strerror(errno));
    return EX_OSFILE;
}
