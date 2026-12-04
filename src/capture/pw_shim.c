/* Recepção dos quadros do PipeWire para a transmissão da tela (Wayland).
 *
 * Em C porque a negociação de formato do PipeWire é feita com as macros de
 * SPA pod (spa_pod_builder_add_object…), que o translate-c do Zig não
 * converte. O resto (portal D-Bus, codificação) está em Zig: capture/portal.zig.
 *
 * Uma thread do PipeWire (pw_thread_loop) recebe os buffers; o último quadro
 * é copiado para um buffer próprio, que o Zig lê com toca_pw_grab. Só
 * memória comum (MemPtr/MemFd, mapeada pelo PipeWire): sem DMA-BUF.
 * Formatos aceitos: BGRx/BGRA (padrão) e RGBx/RGBA (o Zig troca a ordem). */
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <pipewire/pipewire.h>
#include <spa/param/video/format-utils.h>
#include <spa/param/buffers.h>

#define TOCA_PW_MAX_DIM 8192

struct toca_pw {
	struct pw_thread_loop *loop;
	struct pw_context *ctx;
	struct pw_core *core;
	struct pw_stream *stream;
	struct spa_hook listener;
	struct spa_video_info_raw info;
	int have_format;

	pthread_mutex_t mu;
	uint8_t *buf;
	size_t cap;
	uint32_t w, h, stride;
	int rgb;
	uint64_t seq, taken;
	int error;
};

static void on_state(void *data, enum pw_stream_state old, enum pw_stream_state state, const char *err) {
	struct toca_pw *p = data;
	(void)old;
	(void)err;
	/* o compositor parou de compartilhar (ou deu erro): o Zig para a transmissão */
	if (state == PW_STREAM_STATE_ERROR || (state == PW_STREAM_STATE_UNCONNECTED && p->have_format)) {
		pthread_mutex_lock(&p->mu);
		p->error = 1;
		pthread_mutex_unlock(&p->mu);
	}
}

static void on_param_changed(void *data, uint32_t id, const struct spa_pod *param) {
	struct toca_pw *p = data;
	if (param == NULL || id != SPA_PARAM_Format) return;
	struct spa_video_info_raw info;
	memset(&info, 0, sizeof info);
	if (spa_format_video_raw_parse(param, &info) < 0) return;
	if (info.size.width == 0 || info.size.height == 0 || info.size.width > TOCA_PW_MAX_DIM || info.size.height > TOCA_PW_MAX_DIM) return;
	p->info = info;
	p->have_format = 1;
	/* buffers em memória comum, que o PipeWire mapeia para nós */
	uint8_t b[256];
	struct spa_pod_builder bld = SPA_POD_BUILDER_INIT(b, sizeof b);
	const struct spa_pod *params[1];
	params[0] = spa_pod_builder_add_object(&bld, SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,
		SPA_PARAM_BUFFERS_dataType, SPA_POD_CHOICE_FLAGS_Int((1 << SPA_DATA_MemPtr) | (1 << SPA_DATA_MemFd)));
	pw_stream_update_params(p->stream, params, 1);
}

static void on_process(void *data) {
	struct toca_pw *p = data;
	struct pw_buffer *b = pw_stream_dequeue_buffer(p->stream);
	if (b == NULL) return;
	struct spa_buffer *sb = b->buffer;
	if (p->have_format && sb->n_datas > 0) {
		struct spa_data *d = &sb->datas[0];
		uint32_t w = p->info.size.width, h = p->info.size.height;
		int32_t stride = d->chunk ? d->chunk->stride : 0;
		if (stride <= 0) stride = (int32_t)w * 4;
		size_t need = (size_t)stride * h;
		size_t off = d->chunk ? d->chunk->offset : 0;
		/* confere tudo antes de copiar: nada de ler fora do buffer mapeado */
		if (d->data != NULL && (uint32_t)stride >= w * 4 && off <= d->maxsize && need <= d->maxsize - off &&
		    !(d->chunk && (d->chunk->flags & SPA_CHUNK_FLAG_CORRUPTED))) {
			pthread_mutex_lock(&p->mu);
			if (p->cap < need) {
				uint8_t *nb = realloc(p->buf, need);
				if (nb) {
					p->buf = nb;
					p->cap = need;
				}
			}
			if (p->cap >= need) {
				memcpy(p->buf, (uint8_t *)d->data + off, need);
				p->w = w;
				p->h = h;
				p->stride = (uint32_t)stride;
				p->rgb = p->info.format == SPA_VIDEO_FORMAT_RGBx || p->info.format == SPA_VIDEO_FORMAT_RGBA;
				p->seq++;
			}
			pthread_mutex_unlock(&p->mu);
		}
	}
	pw_stream_queue_buffer(p->stream, b);
}

static const struct pw_stream_events stream_events = {
	PW_VERSION_STREAM_EVENTS,
	.state_changed = on_state,
	.param_changed = on_param_changed,
	.process = on_process,
};

void toca_pw_close(struct toca_pw *p);

/* fd: do OpenPipeWireRemote do portal (passa a ser nosso). */
struct toca_pw *toca_pw_open(int fd, uint32_t node_id) {
	pw_init(NULL, NULL);
	struct toca_pw *p = calloc(1, sizeof *p);
	if (p == NULL) {
		close(fd);
		return NULL;
	}
	pthread_mutex_init(&p->mu, NULL);
	p->loop = pw_thread_loop_new("toca-tela", NULL);
	if (p->loop == NULL) goto fail_fd;
	p->ctx = pw_context_new(pw_thread_loop_get_loop(p->loop), NULL, 0);
	if (p->ctx == NULL) goto fail_fd;
	if (pw_thread_loop_start(p->loop) < 0) goto fail_fd;
	pw_thread_loop_lock(p->loop);
	p->core = pw_context_connect_fd(p->ctx, fd, NULL, 0);
	fd = -1; /* o PipeWire fica com o fd (fecha mesmo se falhar) */
	if (p->core == NULL) goto fail_locked;
	p->stream = pw_stream_new(p->core, "toca: transmitir tela",
		pw_properties_new(PW_KEY_MEDIA_TYPE, "Video", PW_KEY_MEDIA_CATEGORY, "Capture", PW_KEY_MEDIA_ROLE, "Screen", NULL));
	if (p->stream == NULL) goto fail_locked;
	pw_stream_add_listener(p->stream, &p->listener, &stream_events, p);

	uint8_t b[1024];
	struct spa_pod_builder bld = SPA_POD_BUILDER_INIT(b, sizeof b);
	const struct spa_pod *params[1];
	struct spa_rectangle def_size = SPA_RECTANGLE(1920, 1080), min_size = SPA_RECTANGLE(1, 1), max_size = SPA_RECTANGLE(TOCA_PW_MAX_DIM, TOCA_PW_MAX_DIM);
	struct spa_fraction def_rate = SPA_FRACTION(30, 1), min_rate = SPA_FRACTION(0, 1), max_rate = SPA_FRACTION(144, 1);
	params[0] = spa_pod_builder_add_object(&bld, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
		SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
		SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
		SPA_FORMAT_VIDEO_format, SPA_POD_CHOICE_ENUM_Id(5, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRA, SPA_VIDEO_FORMAT_RGBx, SPA_VIDEO_FORMAT_RGBA),
		SPA_FORMAT_VIDEO_size, SPA_POD_CHOICE_RANGE_Rectangle(&def_size, &min_size, &max_size),
		SPA_FORMAT_VIDEO_framerate, SPA_POD_CHOICE_RANGE_Fraction(&def_rate, &min_rate, &max_rate));
	if (pw_stream_connect(p->stream, PW_DIRECTION_INPUT, node_id, PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS, params, 1) < 0)
		goto fail_locked;
	pw_thread_loop_unlock(p->loop);
	return p;

fail_locked:
	pw_thread_loop_unlock(p->loop);
fail_fd:
	if (fd >= 0) close(fd);
	toca_pw_close(p);
	return NULL;
}

/* 1 = quadro novo copiado (dims em w/h/stride, rgb = ordem RGBx); 0 = nada
 * novo; -1 = transmissão encerrada; -2 = `cap` pequeno (need = tamanho). */
int toca_pw_grab(struct toca_pw *p, uint8_t *dst, size_t cap, size_t *need, uint32_t *w, uint32_t *h, uint32_t *stride, int *rgb) {
	pthread_mutex_lock(&p->mu);
	int r = 0;
	if (p->error) {
		r = -1;
	} else if (p->seq != p->taken && p->buf != NULL) {
		size_t n = (size_t)p->stride * p->h;
		*need = n;
		if (n > cap) {
			r = -2;
		} else {
			memcpy(dst, p->buf, n);
			*w = p->w;
			*h = p->h;
			*stride = p->stride;
			*rgb = p->rgb;
			p->taken = p->seq;
			r = 1;
		}
	}
	pthread_mutex_unlock(&p->mu);
	return r;
}

/* Tamanho do quadro mais recente (0 = nenhum ainda). */
size_t toca_pw_frame_size(struct toca_pw *p) {
	pthread_mutex_lock(&p->mu);
	size_t n = (size_t)p->stride * p->h;
	pthread_mutex_unlock(&p->mu);
	return n;
}

void toca_pw_close(struct toca_pw *p) {
	if (p == NULL) return;
	if (p->loop) pw_thread_loop_stop(p->loop);
	if (p->stream) pw_stream_destroy(p->stream);
	if (p->core) pw_core_disconnect(p->core);
	if (p->ctx) pw_context_destroy(p->ctx);
	if (p->loop) pw_thread_loop_destroy(p->loop);
	pthread_mutex_destroy(&p->mu);
	free(p->buf);
	free(p);
}
