/* MiniOS Live Config dpkg status merger.
 *
 * Arguments: module snapshot, writable status, previous module baseline,
 * writable info directory, new baseline output, final status output.
 * The caller owns locking and atomic publication of the two temporary outputs.
 */
#include <glib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <sys/stat.h>

typedef struct { char *raw, *key; GHashTable *fields; } Record;
/* Perl's byte-oriented \s includes vertical tab; g_ascii_isspace does not. */
static gboolean whitespace(unsigned char c) {
    return c == ' ' || (c >= '\t' && c <= '\r');
}
static GHashTable *table(void) { return g_hash_table_new(g_str_hash, g_str_equal); }
static void record_free(gpointer data) {
    Record *r = data;
    g_hash_table_destroy(r->fields);
    g_free(r->raw);
    g_free(r->key);
    g_free(r);
}
static const char *field(Record *r, const char *name) {
    const char *s = r ? g_hash_table_lookup(r->fields, name) : NULL;
    return s ? s : "";
}
static void malformed(const char *path, int number, const char *message) {
    fprintf(stderr, "Malformed status paragraph %d in %s: %s\n", number, path, message);
    exit(1);
}
/* Missing optional snapshots and /dev/null mean an empty input. Other stat
 * errors must not silently discard writable state. */
static gboolean input_exists(const char *path, gboolean directory) {
    struct stat st;
    if (stat(path, &st) != 0) {
        if (errno == ENOENT) return FALSE;
        fprintf(stderr, "Cannot stat %s: %s\n", path, strerror(errno));
        exit(1);
    }
    return directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode);
}

static void finish_field(GHashTable *fields, char *key, GString *value) {
    if (key) g_hash_table_insert(fields, key, g_string_free(value, FALSE));
}

static Record *record(char *text, const char *path, int number, gboolean module) {
    Record *r = g_new0(Record, 1);
    size_t length = strlen(text);
    while (length && whitespace(text[length - 1])) length--;
    r->raw = g_strndup(text, length);
    r->fields = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    char **lines = g_strsplit(r->raw, "\n", -1);
    char *current = NULL;
    GString *current_value = NULL;
    for (int i = 0; lines[i]; i++) {
        char *line = lines[i], *colon = strchr(line, ':');
        gboolean valid = colon && colon > line && g_ascii_isalnum(*line);
        if (valid) {
            for (char *p = line; p < colon; p++)
                if (!g_ascii_isalnum(*p) && *p != '-') valid = FALSE;
        }
        if (valid) {
            finish_field(r->fields, current, current_value);
            current = g_ascii_strdown(line, colon - line);
            if (g_hash_table_contains(r->fields, current)) {
                char *msg = g_strdup_printf("duplicate %.*s field", (int)(colon-line), line);
                malformed(path, number, msg);
            }
            char *value = colon + 1;
            if (whitespace(*value)) value++;
            current_value = g_string_new(value);
        } else if (current && (*line == ' ' || *line == '\t')) {
            /* Amortized linear append, including very long Description fields. */
            g_string_append_c(current_value, '\n');
            g_string_append(current_value, line + 1);
        } else if (*line) {
            char *msg = g_strdup_printf("invalid line '%s'", line);
            malformed(path, number, msg);
        }
    }
    finish_field(r->fields, current, current_value);
    g_strfreev(lines);
    const char *required[] = {"package", "version"};
    gboolean needs_version = module && !strstr(field(r, "status"), "not-installed");
    for (int i = 0; i < (needs_version ? 2 : 1); i++) {
        const char *s = field(r, required[i]);
        while (whitespace(*s)) s++;
        if (!*s) malformed(path, number, i ? "missing or empty Version field" : "missing or empty Package field");
    }
    r->key = g_strconcat(field(r, "package"), "\037", field(r, "architecture"), NULL);
    return r;
}
static int order(unsigned char c) {
    if (c == '~') return -1;
    if (!c || g_ascii_isdigit(c)) return 0;
    return g_ascii_isalpha(c) ? c : c + 256;
}
static int verrevcmp(const char *a, const char *b) {
    while (*a || *b) {
        while ((*a && !g_ascii_isdigit(*a)) || (*b && !g_ascii_isdigit(*b))) {
            int d = order(*a) - order(*b);
            if (d) return d;
            if (*a) a++;
            if (*b) b++;
        }
        while (*a == '0') a++;
        while (*b == '0') b++;
        int first = 0;
        while (g_ascii_isdigit(*a) && g_ascii_isdigit(*b)) {
            if (!first) first = *a - *b;
            a++; b++;
        }
        if (g_ascii_isdigit(*a)) return 1;
        if (g_ascii_isdigit(*b)) return -1;
        if (first) return first;
    }
    return 0;
}
/* Match Dpkg::Version's validation at comparison time, including its permissive
 * revision character set. Single, un-compared module versions are left alone,
 * just as in the original helper. */
static void validate_version(const char *s) {
    const char *colon = strchr(s, ':');
    if (colon && !colon[1]) colon = NULL;
    const char *upstream = colon ? colon + 1 : s;
    const char *revision = strrchr(upstream, '-');
    gboolean valid = *s && g_ascii_isdigit(*upstream);
    if (colon) {
        if (colon == s) valid = FALSE;
        for (const char *p = s; p < colon; p++)
            if (!g_ascii_isdigit(*p)) valid = FALSE;
    }
    if (revision && !revision[1]) valid = FALSE;
    for (const char *p = s; *p; p++)
        if (!g_ascii_isalnum(*p) && !strchr("-+:.~", *p)) valid = FALSE;
    if (!valid) {
        fprintf(stderr, "%s is not a valid version\n", s);
        exit(1);
    }
}
static int version_compare(const char *left, const char *right) {
    validate_version(left);
    validate_version(right);
    char *a = g_strdup(left), *b = g_strdup(right);
    char *ac = strchr(a, ':'), *bc = strchr(b, ':');
    if (ac && !ac[1]) ac = NULL;
    if (bc && !bc[1]) bc = NULL;
    if (ac) *ac = '\0';
    if (bc) *bc = '\0';
    /* Compare decimal strings rather than overflowing machine integers. */
    int result = verrevcmp(ac ? a : "0", bc ? b : "0");
    if (!result) {
        char *av = ac ? ac + 1 : a, *bv = bc ? bc + 1 : b;
        char *ar = strrchr(av, '-'), *br = strrchr(bv, '-');
        if (ar) *ar++ = '\0';
        if (br) *br++ = '\0';
        result = verrevcmp(av, bv);
        if (!result) result = verrevcmp(ar ? ar : "0", br ? br : "0");
    }
    g_free(a); g_free(b);
    return result;
}
static GHashTable *parse(const char *path, gboolean module) {
    GHashTable *records = g_hash_table_new_full(g_str_hash, g_str_equal, NULL, record_free);
    if (!input_exists(path, FALSE)) return records;
    char *text;
    GError *error = NULL;
    gsize length;
    if (!g_file_get_contents(path, &text, &length, &error)) {
        fprintf(stderr, "Cannot read %s: %s\n", path, error->message); exit(1);
    }
    if (memchr(text, '\0', length)) {
        fprintf(stderr, "Cannot parse %s: embedded NUL byte\n", path);
        exit(1);
    }
    int number = 0;
    char *paragraph = text;
    while (paragraph) {
        /* Equivalent to splitting on /\n\s*\n/: a run of whitespace is
         * a separator only through its last newline, leaving any indentation
         * after that newline in the next paragraph. Work in-place, linearly. */
        char *next = NULL;
        for (char *p = paragraph; *p;) {
            if (*p != '\n') { p++; continue; }
            char *end = p + 1, *last_newline = p;
            while (whitespace(*end)) {
                if (*end == '\n') last_newline = end;
                end++;
            }
            if (last_newline != p) {
                *p = '\0';
                next = last_newline + 1;
                break;
            }
            p = end;
        }
        char *p = paragraph;
        while (whitespace(*p)) p++;
        if (*p) {
            Record *r = record(paragraph, path, ++number, module);
            Record *old = g_hash_table_lookup(records, r->key);
            if (!module || !old || version_compare(field(r, "version"), field(old, "version")) > 0)
                g_hash_table_replace(records, r->key, r);
            else
                record_free(r);
        }
        paragraph = next;
    }
    g_free(text);
    return records;
}
static gboolean same(Record *a, Record *b) {
    if (!a || !b || g_hash_table_size(a->fields) != g_hash_table_size(b->fields)) return FALSE;
    GHashTableIter it; gpointer key, value;
    g_hash_table_iter_init(&it, a->fields);
    while (g_hash_table_iter_next(&it, &key, &value)) {
        const char *other = g_hash_table_lookup(b->fields, key);
        if (!other || strcmp(value, other)) return FALSE;
    }
    return TRUE;
}
static void index_directory(GHashTable *index, const char *path) {
    if (!input_exists(path, TRUE)) return;
    GError *error = NULL;
    GDir *dir = g_dir_open(path, 0, &error);
    if (!dir) {
        fprintf(stderr, "Cannot read directory %s: %s\n", path, error->message);
        exit(1);
    }
    const char *name;
    while ((name = g_dir_read_name(dir))) {
        if (g_str_has_prefix(name, ".wh.")) name += 4;
        for (const char *p = name; *p; p++)
            if (*p == '.') g_hash_table_add(index, g_strndup(name, p-name+1));
    }
    g_dir_close(dir);
}
static GHashTable *info_index(const char *path) {
    GHashTable *index = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    if (input_exists(path, TRUE)) index_directory(index, path);
    else if (input_exists(path, FALSE)) {
        /* The frontend supplies NUL-delimited paths for writable plus restored
         * persistence layers. Package modules themselves never prove a local edit. */
        char *data; gsize size; GError *error = NULL;
        if (!g_file_get_contents(path, &data, &size, &error)) {
            fprintf(stderr, "Cannot read info directory inventory: %s\n", error->message); exit(1);
        }
        if (size && data[size - 1]) {
            fprintf(stderr, "Invalid info directory inventory\n"); exit(1);
        }
        for (gsize offset = 0; offset < size; offset += strlen(data + offset) + 1)
            index_directory(index, data + offset);
        g_free(data);
    }
    return index;
}
static gboolean local_info(GHashTable *index, Record *r) {
    char *plain = g_strconcat(field(r, "package"), ".", NULL);
    char *arch = g_strconcat(field(r, "package"), ":", field(r, "architecture"), ".", NULL);
    gboolean found = g_hash_table_contains(index, plain)
        || (*field(r, "architecture") && g_hash_table_contains(index, arch));
    g_free(plain); g_free(arch);
    return found;
}
static void write_status(const char *path, GHashTable *records) {
    FILE *f = fopen(path, "w");
    if (!f) { perror(path); exit(1); }
    GList *keys = g_list_sort(g_hash_table_get_keys(records), (GCompareFunc)strcmp);
    for (GList *p = keys; p; p = p->next) {
        Record *r = g_hash_table_lookup(records, p->data);
        if (fprintf(f, "%s\n\n", r->raw) < 0) { perror(path); exit(1); }
    }
    if (fclose(f)) { perror(path); exit(1); }
    g_list_free(keys);
}
int main(int argc, char **argv) {
    if (argc != 7) {
        fprintf(stderr, "Usage: %s MODULE_STATUS CURRENT_STATUS PREVIOUS_BASE CHANGES_INFO BASE_OUT FINAL_OUT\n", argv[0]);
        return 1;
    }
    GHashTable *base = parse(argv[1], TRUE), *current = parse(argv[2], FALSE);
    GHashTable *previous = parse(argv[3], FALSE), *info = info_index(argv[4]);
    GHashTable *final = table();
    GHashTableIter it; gpointer key, value;
    g_hash_table_iter_init(&it, base);
    while (g_hash_table_iter_next(&it, &key, &value)) g_hash_table_insert(final, key, value);
    gboolean has_previous = g_hash_table_size(previous) != 0;
    /* A writable status may itself be yesterday's merged output. Compare
     * against yesterday's module-only baseline to distinguish local changes
     * from stale records left by a detached module. With no baseline, use
     * the migration rules from the original Perl helper. */
    GHashTable *reference = has_previous ? previous : base;
    g_hash_table_iter_init(&it, current);
    while (g_hash_table_iter_next(&it, &key, &value)) {
        Record *r = value, *old = g_hash_table_lookup(reference, key);
        if (same(r, old)) continue;
        if (local_info(info, r) || (old && !strcmp(field(r, "version"), field(old, "version"))))
            g_hash_table_insert(final, key, r);
    }
    g_hash_table_iter_init(&it, reference);
    while (g_hash_table_iter_next(&it, &key, &value))
        if (!g_hash_table_contains(current, key) && (has_previous || local_info(info, value)))
            g_hash_table_remove(final, key);
    write_status(argv[5], base);
    write_status(argv[6], final);
    g_hash_table_destroy(final); /* Borrowed keys and records. */
    g_hash_table_destroy(info);
    g_hash_table_destroy(previous);
    g_hash_table_destroy(current);
    g_hash_table_destroy(base);
    return 0;
}
