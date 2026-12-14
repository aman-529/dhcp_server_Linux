
#define _DEFAULT_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define MAX 1024

struct lease {
    char ip[16], mac[18], host[64], state[16];
    time_t ends;                      
};

static struct lease L[MAX];
static int n = 0;


static struct lease *slot(const char *ip)
{
    int i;
    for (i = 0; i < n; i++)
        if (strcmp(L[i].ip, ip) == 0) break;
    if (i == n) {
        if (n == MAX) return NULL;
        n++;
    }
    memset(&L[i], 0, sizeof L[i]);
    snprintf(L[i].ip, sizeof L[i].ip, "%s", ip);
    strcpy(L[i].mac, "-");
    strcpy(L[i].host, "-");
    return &L[i];
}

static void load(const char *path)
{
    char line[512], a[64];
    struct lease *cur = NULL;
    int y, mo, d, h, mi, s, wd;
    FILE *f = fopen(path, "r");

    if (!f) { perror(path); exit(1); }
    while (fgets(line, sizeof line, f)) {
        if (sscanf(line, "lease %63s {", a) == 1) cur = slot(a);
        else if (!cur) continue;
        else if (line[0] == '}') cur = NULL;
        else if (sscanf(line, " ends %d %d/%d/%d %d:%d:%d", &wd, &y, &mo, &d, &h, &mi, &s) == 7) {
            struct tm t = {0};
            t.tm_year = y - 1900; t.tm_mon = mo - 1; t.tm_mday = d;
            t.tm_hour = h; t.tm_min = mi; t.tm_sec = s;
            cur->ends = timegm(&t);    /* dhcpd writes UTC */
        }
        else if (sscanf(line, " binding state %15[a-z]", cur->state) == 1) ;
        else if (sscanf(line, " hardware ethernet %17[0-9a-fA-F:]", cur->mac) == 1) ;
        else sscanf(line, " client-hostname \"%63[^\"]", cur->host);
    }
    fclose(f);
}

static int active(const struct lease *l)
{
    return strcmp(l->state, "active") == 0 && (l->ends == 0 || l->ends > time(NULL));
}

int main(int argc, char **argv)
{
    int i, staff = 0, guest = 0;

    if (argc != 2 && !(argc == 5 && strcmp(argv[2], "--find") == 0)) {
        fprintf(stderr, "Usage: %s <leases> [--find <host> <net-prefix>]\n", argv[0]);
        return 2;
    }
    load(argv[1]);

    if (argc == 5) {
        struct lease *best = NULL;
        for (i = 0; i < n; i++) {
            if (!active(&L[i]) || strncmp(L[i].ip, argv[4], strlen(argv[4]))) continue;
            if (strcmp(L[i].host, argv[3]) == 0 && (!best || L[i].ends > best->ends))
                best = &L[i];
        }
        if (!best) return 1;
        puts(best->ip);
        return 0;
    }

    printf("  %-9s %-16s %-18s %-14s %-10s %s\n",
           "NETWORK", "IP ADDRESS", "MAC ADDRESS", "DEVICE", "TIME LEFT", "EXPIRES AT");
    for (i = 0; i < n; i++) {
        char left[40] = "never", when[32] = "never";
        const char *net;
        if (!active(&L[i])) continue;
        if (strncmp(L[i].ip, "192.168.10.", 11) == 0) { net = "StaffNet"; staff++; }
        else if (strncmp(L[i].ip, "192.168.20.", 11) == 0) { net = "GuestNet"; guest++; }
        else net = "Other";
        if (L[i].ends) {
            long r = (long)(L[i].ends - time(NULL));
            snprintf(left, sizeof left, "%ldh %02ldm %02lds", r / 3600, r % 3600 / 60, r % 60);
            strftime(when, sizeof when, "%d %b %H:%M", localtime(&L[i].ends));
        }
        printf("  %-9s %-16s %-18s %-14.14s %-10s %s\n", net, L[i].ip, L[i].mac, L[i].host, left, when);
    }
    printf("\n  Active dynamic leases: StaffNet %d, GuestNet %d\n", staff, guest);
    return 0;
}
