/* Webcam pelo V4L2 (para transmitir a câmera na call).
 *
 * Em C porque as constantes VIDIOC_* são macros _IOWR que o translate-c do
 * Zig não converte. A decodificação (MJPEG → BGRX) e a conversão (YUYV) ficam
 * no Zig: capture/camera.zig.
 *
 * Preferência: MJPEG no tamanho pedido (câmeras USB só dão 720p30 assim) e,
 * sem MJPEG, YUYV 640×480. Buffers mmap; leitura sem bloquear (poll 0). */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <linux/videodev2.h>

#define TOCA_V4L2_BUFS 4
/* um quadro MJPEG/YUYV de câmera não passa disto (1080p YUYV = 4 MB) */
#define TOCA_V4L2_MAX_FRAME (8u << 20)

struct toca_v4l2 {
	int fd;
	uint32_t w, h;
	int mjpeg;
	unsigned nbufs;
	void *start[TOCA_V4L2_BUFS];
	size_t len[TOCA_V4L2_BUFS];
};

static int xioctl(int fd, unsigned long req, void *arg) {
	int r;
	do r = ioctl(fd, req, arg);
	while (r < 0 && errno == EINTR);
	return r;
}

static int try_format(int fd, uint32_t fourcc, uint32_t w, uint32_t h, struct v4l2_format *out) {
	struct v4l2_format f;
	memset(&f, 0, sizeof f);
	f.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	f.fmt.pix.width = w;
	f.fmt.pix.height = h;
	f.fmt.pix.pixelformat = fourcc;
	f.fmt.pix.field = V4L2_FIELD_NONE;
	if (xioctl(fd, VIDIOC_S_FMT, &f) < 0) return -1;
	if (f.fmt.pix.pixelformat != fourcc) return -1;
	if (f.fmt.pix.width == 0 || f.fmt.pix.height == 0 || f.fmt.pix.width > 4096 || f.fmt.pix.height > 4096) return -1;
	*out = f;
	return 0;
}

void toca_v4l2_close(struct toca_v4l2 *p);

/* Abre `dev` e começa a capturar. NULL = não é câmera / não deu. */
struct toca_v4l2 *toca_v4l2_open(const char *dev, uint32_t want_w, uint32_t want_h, uint32_t fps, uint32_t *w, uint32_t *h, int *mjpeg) {
	int fd = open(dev, O_RDWR | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) return NULL;
	struct v4l2_capability cap;
	memset(&cap, 0, sizeof cap);
	uint32_t caps = 0;
	if (xioctl(fd, VIDIOC_QUERYCAP, &cap) == 0) caps = (cap.capabilities & V4L2_CAP_DEVICE_CAPS) ? cap.device_caps : cap.capabilities;
	if (!(caps & V4L2_CAP_VIDEO_CAPTURE) || !(caps & V4L2_CAP_STREAMING)) {
		close(fd);
		return NULL;
	}
	struct toca_v4l2 *p = calloc(1, sizeof *p);
	if (p == NULL) {
		close(fd);
		return NULL;
	}
	p->fd = fd;
	struct v4l2_format f;
	if (try_format(fd, V4L2_PIX_FMT_MJPEG, want_w, want_h, &f) == 0) {
		p->mjpeg = 1;
	} else if (try_format(fd, V4L2_PIX_FMT_YUYV, 640, 480, &f) == 0) {
		p->mjpeg = 0;
	} else {
		goto fail;
	}
	p->w = f.fmt.pix.width;
	p->h = f.fmt.pix.height;

	/* quadros por segundo (o driver pode ignorar) */
	struct v4l2_streamparm sp;
	memset(&sp, 0, sizeof sp);
	sp.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	sp.parm.capture.timeperframe.numerator = 1;
	sp.parm.capture.timeperframe.denominator = fps;
	(void)xioctl(fd, VIDIOC_S_PARM, &sp);

	struct v4l2_requestbuffers rb;
	memset(&rb, 0, sizeof rb);
	rb.count = TOCA_V4L2_BUFS;
	rb.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	rb.memory = V4L2_MEMORY_MMAP;
	if (xioctl(fd, VIDIOC_REQBUFS, &rb) < 0 || rb.count < 2) goto fail;
	p->nbufs = rb.count > TOCA_V4L2_BUFS ? TOCA_V4L2_BUFS : rb.count;
	for (unsigned i = 0; i < p->nbufs; i++) {
		struct v4l2_buffer b;
		memset(&b, 0, sizeof b);
		b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
		b.memory = V4L2_MEMORY_MMAP;
		b.index = i;
		if (xioctl(fd, VIDIOC_QUERYBUF, &b) < 0) goto fail;
		void *m = mmap(NULL, b.length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, b.m.offset);
		if (m == MAP_FAILED) goto fail;
		p->start[i] = m;
		p->len[i] = b.length;
		if (xioctl(fd, VIDIOC_QBUF, &b) < 0) goto fail;
	}
	enum v4l2_buf_type t = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	if (xioctl(fd, VIDIOC_STREAMON, &t) < 0) goto fail;
	*w = p->w;
	*h = p->h;
	*mjpeg = p->mjpeg;
	return p;
fail:
	toca_v4l2_close(p);
	return NULL;
}

/* 1 = quadro novo em dst (len bytes); 0 = nada ainda; -1 = a câmera sumiu
 * ou deu erro; -2 = `cap` pequeno (len = tamanho necessário). */
int toca_v4l2_grab(struct toca_v4l2 *p, uint8_t *dst, size_t cap, size_t *len) {
	struct pollfd pf = {.fd = p->fd, .events = POLLIN};
	int r = poll(&pf, 1, 0);
	if (r < 0) return errno == EINTR ? 0 : -1;
	if (r == 0) return 0;
	if (pf.revents & (POLLERR | POLLHUP | POLLNVAL)) return -1;
	struct v4l2_buffer b;
	memset(&b, 0, sizeof b);
	b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	b.memory = V4L2_MEMORY_MMAP;
	if (xioctl(p->fd, VIDIOC_DQBUF, &b) < 0) return errno == EAGAIN ? 0 : -1;
	int ret = 1;
	if (b.index >= p->nbufs || b.bytesused > p->len[b.index] || b.bytesused > TOCA_V4L2_MAX_FRAME || (b.flags & V4L2_BUF_FLAG_ERROR)) {
		ret = 0; /* quadro quebrado: descarta */
	} else if (b.bytesused > cap) {
		*len = b.bytesused;
		ret = -2;
	} else {
		memcpy(dst, p->start[b.index], b.bytesused);
		*len = b.bytesused;
	}
	if (xioctl(p->fd, VIDIOC_QBUF, &b) < 0) return -1;
	return ret;
}

void toca_v4l2_close(struct toca_v4l2 *p) {
	if (p == NULL) return;
	enum v4l2_buf_type t = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	(void)xioctl(p->fd, VIDIOC_STREAMOFF, &t);
	for (unsigned i = 0; i < p->nbufs; i++)
		if (p->start[i]) munmap(p->start[i], p->len[i]);
	close(p->fd);
	free(p);
}
