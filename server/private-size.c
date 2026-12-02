// private-size PATH...: the bytes deleting the files under each PATH would free, as APFS counts each file's private
// size (its blocks no clone shares). Summed over a clone, as brain's install-mini.sh keeps the data dir, that is the
// clone's own share, read from the volume rather than estimated. Exit 2 when a file lacks the attribute: the sum would
// undercount, so it is not printed.
#include <fts.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/attr.h>
#include <unistd.h>

// getattrlist's answer: its length, the attributes it returned, then the private size.
struct answer {
    uint32_t length;
    attribute_set_t returned;
    off_t private_size;
} __attribute__((packed));

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: private-size PATH...\n");
        return 1;
    }
    struct attrlist want = {
        .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_RETURNED_ATTRS, .forkattr = ATTR_CMNEXT_PRIVATESIZE};
    unsigned long long sum = 0;
    FTS *walk = fts_open(argv + 1, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (!walk) {
        perror("fts_open");
        return 1;
    }
    for (FTSENT *entry; (entry = fts_read(walk));) {
        if (entry->fts_info == FTS_ERR || entry->fts_info == FTS_DNR || entry->fts_info == FTS_NS) {
            fprintf(stderr, "%s: cannot read\n", entry->fts_path);
            return 1;
        }
        if (entry->fts_info != FTS_F) continue;
        struct answer got;
        if (getattrlist(entry->fts_path, &want, &got, sizeof got, FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW) != 0) {
            perror(entry->fts_path);
            return 1;
        }
        if (!(got.returned.forkattr & ATTR_CMNEXT_PRIVATESIZE)) {
            fprintf(stderr, "%s: no private size\n", entry->fts_path);
            return 2;
        }
        sum += got.private_size;
    }
    printf("%llu\n", sum);
    return 0;
}
