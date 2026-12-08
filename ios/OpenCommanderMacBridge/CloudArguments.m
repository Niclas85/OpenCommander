#import <Foundation/Foundation.h>
#import <crt_externs.h>
#import <errno.h>
#import <fcntl.h>
#import <signal.h>
#import <spawn.h>
#import <sys/event.h>
#import <sys/wait.h>
#import <unistd.h>
#import <stdlib.h>

static volatile sig_atomic_t terminationRequested;
static void noteTermination(int signalNumber) {
    (void)signalNumber;
    terminationRequested = 1;
}

// Browser login holds a fixed loopback port. Keep the backend tied to this
// host even when it dies without running AppKit's normal shutdown callbacks.
static int runAuthorization(char **argv) {
    pid_t host = getppid();
    if (host <= 1) return 125;
    int queue = kqueue();
    if (queue < 0) return 125;
    int result = 125;
    struct kevent watches[2];
    struct sigaction action = { .sa_handler = noteTermination };
    sigemptyset(&action.sa_mask);
    EV_SET(&watches[0], (uintptr_t)host, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    EV_SET(&watches[1], SIGTERM, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    if (fcntl(queue, F_SETFD, FD_CLOEXEC) == 0 &&
        sigaction(SIGTERM, &action, NULL) == 0 &&
        kevent(queue, watches, 2, NULL, 0, NULL) == 0 && getppid() == host && !terminationRequested) {
        pid_t worker;
        result = 126;
        if (posix_spawn(&worker, argv[0], NULL, NULL, argv, *_NSGetEnviron()) == 0) {
            struct kevent event;
            EV_SET(&event, (uintptr_t)worker, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
            BOOL watchingWorker = kevent(queue, &event, 1, NULL, 0, NULL) == 0;
            while (true) {
                int status;
                pid_t ended = waitpid(worker, &status, WNOHANG);
                if (ended == worker) {
                    result = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
                    break;
                }
                if (ended < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                if (watchingWorker && getppid() == host && !terminationRequested) {
                    int count = kevent(queue, NULL, 0, &event, 1, NULL);
                    if (count == -1 && errno == EINTR) continue;
                    if (count == 1 && event.filter == EVFILT_PROC && event.ident == (uintptr_t)worker) continue;
                }
                // The worker is still our unreaped child, so its PID has
                // not been recycled. Its private OAuth draft is disposable.
                kill(worker, SIGKILL);
                while (waitpid(worker, &status, 0) < 0 && errno == EINTR) {}
                break;
            }
        }
    }
    close(queue);
    return result;
}

// Foundation Process decomposes argv Unicode. Carry exact UTF-8 as ASCII
// and start the backend without a shell or credential logging.
int main(void) {
    @autoreleasepool {
        const char *wire = getenv("OPENCOMMANDER_CLOUD_ARGV");
        if (!wire || strlen(wire) > 512 * 1024) return 125;
        NSData *data = [[NSData alloc] initWithBase64EncodedString:@(wire) options:0];
        unsetenv("OPENCOMMANDER_CLOUD_ARGV");
        const char *guarded = getenv("OPENCOMMANDER_CLOUD_AUTHORIZATION");
        BOOL supervise = guarded && strcmp(guarded, "1") == 0;
        unsetenv("OPENCOMMANDER_CLOUD_AUTHORIZATION");
        id payload = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![payload isKindOfClass:[NSArray class]] || [payload count] != 2) return 125;
        NSString *binary = payload[0];
        NSArray *arguments = payload[1];
        if (![binary isKindOfClass:[NSString class]] || ![binary hasPrefix:@"/"] ||
            ![arguments isKindOfClass:[NSArray class]] || arguments.count > 4096) return 125;
        NSMutableArray *values = [NSMutableArray arrayWithObject:binary];
        [values addObjectsFromArray:arguments];
        char **argv = calloc(values.count + 1, sizeof(char *));
        if (!argv) return 125;
        for (NSUInteger i = 0; i < values.count; i++) {
            if (![values[i] isKindOfClass:[NSString class]]) return 125;
            NSData *utf8 = [values[i] dataUsingEncoding:NSUTF8StringEncoding];
            if (!utf8 || utf8.length > 64 * 1024 || memchr(utf8.bytes, 0, utf8.length)) return 125;
            argv[i] = strdup([values[i] UTF8String]);
            if (!argv[i]) return 125;
        }
        if (supervise) return runAuthorization(argv);
        execv(argv[0], argv);
        return 126;
    }
}
