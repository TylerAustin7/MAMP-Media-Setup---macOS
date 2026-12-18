use strict;
use warnings;

my ($kind, $source, $output, @options) = @ARGV;
open my $input, '<:raw', $source or die "Cannot read $source: $!\n";
local $/;
my $text = <$input>;
close $input;
my $eol = $text =~ /\r\n/ ? "\r\n" : "\n";
$text =~ s/\r\n/\n/g;

sub set_ini {
    my ($config, $name, $value) = @_;
    my $line = "$name = $value";
    unless ($$config =~ s/^[ \t]*\Q$name\E[ \t]*=[^;\n]*(;[^\n]*)?/$line . (defined($1) ? " $1" : "")/egmi) {
        unless ($$config =~ s/^[ \t]*;[ \t]*\Q$name\E[ \t]*=[^\n]*/$line/mi) {
            $$config = "$line\n" . $$config;
        }
    }
}

sub set_extension {
    my ($config, $module, $mode) = @_;
    return if $mode eq 'keep';
    my $count = 0;
    my $pattern = qr{^[ \t]*(?:;[ \t]*|MAMP_[a-z0-9_]+_MAMP)?extension[ \t]*=[ \t]*(?:["']?)(?:[^;\n"']*/)?\Q$module\E(?:\.so)?(?:["']?)[ \t]*(?:;[^\n]*)?$}mi;
    $$config =~ s{$pattern}{
        if ($mode eq 'builtin') { "; $module is built into this PHP version" }
        elsif (!$count++) { "extension=$module.so" }
        else { "; duplicate $module extension disabled by MAMP Media Setup" }
    }eg;
    $$config = "extension=$module.so\n" . $$config if $mode eq 'shared' && !$count;
}

sub extend_path {
    my ($current, $extra) = @_;
    return $current if grep { $_ eq $extra } split /:/, $current;
    return "$current:$extra";
}

if ($kind eq 'php') {
    my ($upload, $gmp, $imagick, $hook) = @options;
    my ($global, $site) = ($text, '');
    if ($text =~ /^[ \t]*\[(?:PATH|HOST)[ \t]*=/mi) {
        ($global, $site) = (substr($text, 0, $-[0]), substr($text, $-[0]));
    }
    if ($upload eq 'yes') {
        set_ini(\$global, 'file_uploads', 'On');
        set_ini(\$global, 'upload_max_filesize', '2G');
        set_ini(\$global, 'post_max_size', '2112M');
        set_ini(\$global, 'memory_limit', '2304M');
        set_ini(\$global, 'max_input_time', '300');
        set_ini(\$global, 'max_input_vars', '1000');
        set_ini(\$global, 'max_execution_time', '120');
    }
    set_extension(\$global, 'gmp', $gmp);
    set_extension(\$global, 'imagick', $imagick);
    if (length $hook) {
        my @assigned = $global =~ /^[ \t]*auto_prepend_file[ \t]*=[ \t]*([^\n;]*)/gmi;
        if (grep { my $value = $_; $value =~ s/^[ \t"']+|[ \t"']+$//g; length($value) && $value ne $hook && $value !~ /^none$/i } @assigned) {
            print "Existing PHP auto_prepend_file preserved. Use the absolute FFmpeg paths shown in the app for this PHP configuration.\n";
        } elsif ($text =~ /^[ \t]*open_basedir[ \t]*=[ \t]*[^\s;]+/mi) {
            print "PHP open_basedir is configured. Use the absolute FFmpeg paths shown in the app.\n";
        } else {
            set_ini(\$global, 'auto_prepend_file', qq{"$hook"});
        }
    }
    $text = $global . ($site // '');
} elsif ($kind eq 'apache') {
    my ($upload, $ffmpeg) = @options;
    if ($upload eq 'yes') {
        my $global = 0;
        my $depth = 0;
        my @lines = split /\n/, $text, -1;
        for my $line (@lines) {
            --$depth if $line =~ /^\s*<\//;
            if ($line =~ /^([ \t]*LimitRequestBody[ \t]+)([0-9]+)([ \t]*(?:#.*)?)$/i) {
                next if $depth != 0;
                $global = 1;
                $line = $1 . '2214592512' . $3 if $2 > 0 && $2 < 2214592512;
            }
            ++$depth if $line =~ /^\s*<[^\/!#]/;
        }
        $text = join "\n", @lines;
        if (!$global) {
            $text =~ s/^([ \t]*ServerRoot[ \t]+[^\n]+)$/$1\n\n# MAMP Media Setup upload body limit\nLimitRequestBody 2214592512/mi
                or die "Could not locate the Apache ServerRoot in $source\n";
        }
    }
    if (length $ffmpeg) {
        my $default = "/usr/bin:/bin:/usr/sbin:/sbin:$ffmpeg";
        $text =~ s{(^[ \t]*FastCgiServer[ \t]+/Applications/MAMP/fcgi-bin/php\.fcgi[ \t]+[^\n]+)}{
            my $line = $1;
            $line =~ s{(-initial-env[ \t]+PATH=)([^ \t\n]+)}{$1 . extend_path($2, $ffmpeg)}e
                or $line .= " -initial-env PATH=$default";
            $line;
        }gme;
        $text =~ s{(^[ \t]*<Directory "/Applications/MAMP/fcgi-bin/">[ \t]*\n)(.*?)(^[ \t]*</Directory>)}{
            my ($start, $contents, $end) = ($1, $2, $3);
            $contents =~ s{(^[ \t]*SetEnv[ \t]+PATH[ \t]+)([^ \t\n]+)}{$1 . extend_path($2, $ffmpeg)}me
                or $contents = "        SetEnv PATH $default\n" . $contents;
            $start . $contents . $end;
        }msge;
    }
} elsif ($kind eq 'nginx') {
    my ($upload) = @options;
    if ($upload eq 'yes') {
        my @lines = split /\n/, $text, -1;
        my ($http_depth, $depth, $http_line, $has_limit) = (undef, 0, undef, 0);
        for my $index (0 .. $#lines) {
            my $line = $lines[$index];
            if ($line =~ /^[ \t]*http[ \t]*\{[ \t]*(?:#.*)?$/) {
                $http_depth = $depth + 1;
                $http_line = $index;
            }
            if (defined($http_depth) && $depth == $http_depth &&
                $line =~ /^([ \t]*client_max_body_size[ \t]+)(\d+)([kKmMgG]?)([ \t]*;[^\n]*)$/) {
                my ($start, $size, $unit, $end) = ($1, $2, lc $3, $4);
                my %scale = ('' => 1, k => 1024, m => 1048576, g => 1073741824);
                $has_limit = 1;
                $lines[$index] = $start . '2112m' . $end if $size && $size * $scale{$unit} < 2214592512;
            }
            $line =~ s/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\$\{[^}]*\}|#.*//g;
            $depth += ($line =~ tr/{/{/) - ($line =~ tr/}/}/);
            undef $http_depth if defined($http_depth) && $depth < $http_depth;
        }
        die "Could not locate the nginx http block in $source\n" if !defined $http_line;
        splice @lines, $http_line + 1, 0, '    client_max_body_size 2112m;' unless $has_limit;
        $text = join "\n", @lines;
    }
} else {
    die "Unknown configuration type: $kind\n";
}

$text =~ s/\n/$eol/g if $eol eq "\r\n";
open my $result, '>:raw', $output or die "Cannot write $output: $!\n";
print {$result} $text;
close $result or die "Cannot save $output: $!\n";
