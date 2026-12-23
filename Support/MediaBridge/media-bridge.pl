#!/usr/bin/perl
# macOS 15.4+ "Şimdi Çalıyor" bilgisini yalnız Apple imzalı süreçlere verir. Bu betik, sistemin kendi /usr/bin/perl'ü
# içinde OpenIsland'in küçük MediaBridge kitaplığını çalıştırır. Ağ kullanmaz, dosya yazmaz.
#   media-bridge.pl <MediaBridge.dylib> stream | send <komut> | seek <mikrosaniye>
use strict;
use warnings;
use DynaLoader;

my ($library, $command, $value) = @ARGV;
defined $command or die "kullanım: media-bridge.pl <kitaplık> stream|send|seek [değer]\n";
$ENV{OPENISLAND_MEDIA_COMMAND} = $command;
$ENV{OPENISLAND_MEDIA_VALUE} = defined $value ? $value : '';
my $handle = DynaLoader::dl_load_file($library, 0) or die DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, 'openisland_media_bridge') or die "simge bulunamadı\n";
DynaLoader::dl_install_xsub('main::media_bridge', $symbol);
media_bridge();
