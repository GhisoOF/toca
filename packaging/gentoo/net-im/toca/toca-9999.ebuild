# Copyright 2026
# Distributed under the terms of the WTFPL v2

EAPI=8

inherit desktop

DESCRIPTION="Cliente nativo do Stoat (ex-Revolt) com visual de TUI, em Zig"
HOMEPAGE="https://github.com/ghisoof/toca"

if [[ ${PV} == 9999 ]]; then
	inherit git-r3
	EGIT_REPO_URI="https://github.com/ghisoof/toca.git"
else
	SRC_URI="https://github.com/ghisoof/toca/archive/v${PV}.tar.gz -> ${P}.tar.gz"
	KEYWORDS="~amd64"
fi

# AGPL-3: src/data/emoji.tsv, embutido no binário
LICENSE="WTFPL-2 AGPL-3"
SLOT="0"
IUSE="+voice"

# Zig 0.17 ainda não está no ::gentoo — aponte ZIG para o binário oficial
# (ex.: ZIG=/opt/zig-0.17.1/zig emerge toca) ou use dev-lang/zig-bin quando existir.
BDEPEND="virtual/pkgconfig"
DEPEND="
	media-libs/libsdl2[X,sound]
	media-libs/freetype
	media-libs/fontconfig
	media-libs/opus
	net-libs/libdatachannel
"
RDEPEND="${DEPEND}
	x11-misc/xdg-utils
	media-fonts/noto-emoji
"

# o build não baixa nada: todas as dependências vêm do sistema
src_compile() {
	local zig="${ZIG:-zig}"
	"${zig}" build -Drelease=true -Dstrip=false --prefix "${S}/out" \
		--cache-dir "${T}/zig-cache" --global-cache-dir "${T}/zig-global" \
		|| die "zig build falhou"
}

src_test() {
	local zig="${ZIG:-zig}"
	"${zig}" build test --cache-dir "${T}/zig-cache" --global-cache-dir "${T}/zig-global" || die
}

src_install() {
	dobin out/bin/toca
	domenu packaging/toca.desktop
	doicon -s scalable packaging/toca.svg
	dodoc README.md docs/temas.md
	docinto themes
	dodoc themes/*.json
}
