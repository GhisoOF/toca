/* Cabeçalhos C usados pelo toca (traduzidos pelo build com addTranslateC). */
#define SDL_MAIN_HANDLED
#include <SDL2/SDL.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_SYNTHESIS_H
#include <fontconfig/fontconfig.h>
#include <opus/opus.h>
#include <rtc/rtc.h>
#include <time.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <signal.h>
#include <fcntl.h>
/* decodificação de imagens (só no processo --decode-helper) */
#include <webp/decode.h>
#include <png.h>
#include <turbojpeg.h>
/* vídeo VP8 (decodificação só no processo --video-helper) */
#include <vpx/vpx_decoder.h>
#include <vpx/vp8dx.h>
#include <vpx/vpx_encoder.h>
#include <vpx/vp8cx.h>
/* captura de tela para transmitir (X11 com MIT-SHM) */
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <sys/ipc.h>
#include <sys/shm.h>
#include <X11/extensions/XShm.h>
/* Wayland: portal ScreenCast (D-Bus) + PipeWire (capture/pw_shim.c) */
#include <dbus/dbus.h>
#include <stdint.h>
#include <stddef.h>
struct toca_pw;
struct toca_pw *toca_pw_open(int fd, uint32_t node_id);
int toca_pw_grab(struct toca_pw *p, uint8_t *dst, size_t cap, size_t *need, uint32_t *w, uint32_t *h, uint32_t *stride, int *rgb);
size_t toca_pw_frame_size(struct toca_pw *p);
void toca_pw_close(struct toca_pw *p);
/* webcam: V4L2 (capture/v4l2_shim.c) */
struct toca_v4l2;
struct toca_v4l2 *toca_v4l2_open(const char *dev, uint32_t want_w, uint32_t want_h, uint32_t fps, uint32_t *w, uint32_t *h, int *mjpeg);
int toca_v4l2_grab(struct toca_v4l2 *p, uint8_t *dst, size_t cap, size_t *len);
void toca_v4l2_close(struct toca_v4l2 *p);
