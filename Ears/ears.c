// The second listener: Whisper, in a process of its own. It gets sound on stdin and gives words on stdout.
// It opens no microphone, no file but the model, and no connection. It ends when Tayyar ends.
// Job:    int32 magic 'EARS', id, kind (0 which language, 1 words), language (0 Arabic, 1 English), audio context; int32 n; n floats, 16 kHz mono
// Answer: id \t kind \t P(Arabic) \t P(English) \t milliseconds \t words \n
#include <ggml-backend.h>
#include <whisper.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

typedef struct { int32_t magic, id, kind, lang, ctx, n; } Head;
static struct { Head h; float *s; int full; } slot;
static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t c = PTHREAD_COND_INITIALIZER;
static atomic_int newest;                       // a job that is not the newest one is given up
static int mine;

static void quiet(enum ggml_log_level l, const char *t, void *u) { (void)l; (void)t; (void)u; }
static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec * 1e3 + t.tv_usec / 1e3; }
static int all(void *p, size_t n) { return fread(p, 1, n, stdin) == n; }
static bool old(void *u) { (void)u; return atomic_load(&newest) != mine; }
static bool never(struct whisper_context *w, struct whisper_state *s, void *u) { (void)w; (void)s; (void)u; return false; }

static void *reader(void *u) {
    (void)u;
    for (;;) {
        Head h; if (!all(&h, sizeof h) || h.magic != 0x53524145 || h.n < 0 || h.n > 16000 * 330) _exit(0);
        float *s = malloc(sizeof(float) * (h.n + 1)); if (!all(s, sizeof(float) * h.n)) _exit(0);
        atomic_store(&newest, h.id);
        pthread_mutex_lock(&m); if (slot.full) free(slot.s);
        slot.h = h; slot.s = s; slot.full = 1; pthread_cond_signal(&c); pthread_mutex_unlock(&m);
    }
}

static struct whisper_full_params plain(int ctx, const char *lang) {
    struct whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.print_progress = p.print_realtime = p.print_timestamps = p.print_special = false; p.no_context = true; p.no_timestamps = true;
    p.temperature_inc = 0; p.greedy.best_of = 1; p.audio_ctx = ctx; p.language = lang; p.suppress_blank = true; p.n_threads = 4;
    return p;
}

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "ears MODEL LIBRARIES\n"); return 2; }
    whisper_log_set(quiet, 0); ggml_log_set(quiet, 0);
    ggml_backend_load_all_from_path(argv[2]);
    struct whisper_context_params cp = whisper_context_default_params(); cp.use_gpu = true; cp.flash_attn = true;
    struct whisper_context *w = whisper_init_from_file_with_params(argv[1], cp); if (!w) return 1;
    float *z = calloc(16000, sizeof(float)); int ar = whisper_lang_id("ar"), en = whisper_lang_id("en"), nl = whisper_lang_max_id() + 1; float *pr = calloc(nl, sizeof(float));
    { struct whisper_full_params p = plain(300, "en"); whisper_full(w, p, z, 16000); }      // the first run is slow: do it now
    printf("ready\n"); fflush(stdout);
    pthread_t t; pthread_create(&t, 0, reader, 0);
    for (;;) {
        pthread_mutex_lock(&m); while (!slot.full) pthread_cond_wait(&c, &m);
        Head h = slot.h; float *s = slot.s; slot.full = 0; pthread_mutex_unlock(&m);
        mine = h.id; double t0 = now(); float pa = 0, pe = 0; char *out = calloc(1, 1); int bad = 0;
        if (h.kind == 0) {
            // whisper_full keeps the length of the sound that the next language check uses. It stops before it does any work.
            struct whisper_full_params p = plain(h.ctx, "en"); p.encoder_begin_callback = never; whisper_full(w, p, z, 16000);
            memset(pr, 0, sizeof(float) * nl);
            if (whisper_pcm_to_mel(w, s, h.n, 4) == 0 && whisper_lang_auto_detect(w, 0, 4, pr) >= 0) { pa = pr[ar]; pe = pr[en]; } else bad = 1;
        } else {
            struct whisper_full_params p = plain(h.ctx, h.lang ? "en" : "ar"); p.abort_callback = old;
            p.no_timestamps = h.n < 16000 * 29;             // over 30 seconds it needs the times, or it loses words between two parts
            if (whisper_full(w, p, s, h.n) != 0) bad = 1;
            else for (int i = 0, k = whisper_full_n_segments(w); i < k; i++) {
                const char *x = whisper_full_get_segment_text(w, i); out = realloc(out, strlen(out) + strlen(x) + 1); strcat(out, x);
            }
        }
        for (char *x = out; *x; x++) if (*x == '\n' || *x == '\t' || *x == '\r') *x = ' ';
        printf("%d\t%d\t%.4f\t%.4f\t%.0f\t%s\n", h.id, bad ? 9 : h.kind, pa, pe, now() - t0, bad ? "" : out); fflush(stdout);
        free(out); free(s);
    }
}
