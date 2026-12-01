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
