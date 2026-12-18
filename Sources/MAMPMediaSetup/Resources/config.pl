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

sub raise_limit {
    my ($config, $name, $value, $minimum) = @_;
    # PHP uses the last active global assignment. Leave higher and unlimited
    # settings intact, including settings written with quoted size suffixes.
    my @values = $$config =~ /^[ \t]*\Q$name\E[ \t]*=[ \t]*([^;\n]*)/gmi;
    if (@values && $values[-1] =~ /^\s*["']?(-?\d+)([KMG]?)["']?\s*$/i) {
        my ($number, $unit) = ($1, uc($2));
        my %scale = ('' => 1, K => 1024, M => 1048576, G => 1073741824);
        return if $number * $scale{$unit} >= $minimum;
        return if $name eq 'memory_limit' && $number == -1;
        return if $number == 0 && $name =~ /^(?:post_max_size|max_input_time|max_execution_time)$/;
    }
    set_ini($config, $name, $value);
}

sub extend_path {
    my ($current, $extra) = @_;
    my $quote = $current =~ s/^(["'])(.*)\1$/$2/ ? $1 : '';
    unless (grep { $_ eq $extra } split /:/, $current) {
        $current .= ':' if length $current;
        $current .= $extra;
    }
    return "$quote$current$quote";
}

sub extend_assignment {
    my ($token, $extra) = @_;
    return 'PATH=' . extend_path($token, $extra) if $token =~ s/^PATH=//;
    # Apache also accepts a quoted argument enclosing the entire assignment.
    my $quote = substr($token, 0, 1);
    return $quote . 'PATH=' . extend_path(substr($token, 6, -1), $extra) . $quote;
}

if ($kind eq 'php') {
    my ($upload, $gmp, $imagick, $hook) = @options;
    my ($global, $site) = ($text, '');
    if ($text =~ /^[ \t]*\[(?:PATH|HOST)[ \t]*=/mi) {
        ($global, $site) = (substr($text, 0, $-[0]), substr($text, $-[0]));
    }
    if ($upload eq 'yes') {
        set_ini(\$global, 'file_uploads', 'On');
        raise_limit(\$global, 'upload_max_filesize', '2G', 2048 * 1048576);
        raise_limit(\$global, 'post_max_size', '2112M', 2112 * 1048576);
        raise_limit(\$global, 'memory_limit', '2304M', 2304 * 1048576);
        raise_limit(\$global, 'max_input_time', '300', 300);
        raise_limit(\$global, 'max_execution_time', '120', 120);
    }
    set_extension(\$global, 'gmp', $gmp);
    set_extension(\$global, 'imagick', $imagick);
    if (length $hook) {
        my @assigned = $global =~ /^[ \t]*auto_prepend_file[ \t]*=[ \t]*([^\n;]*)/gmi;
        if (grep { my $value = $_; $value =~ s/^[ \t"']+|[ \t"']+$//g; length($value) && $value ne $hook && $value !~ /^none$/i } @assigned) {
            print "Existing PHP auto_prepend_file preserved. Use the absolute FFmpeg paths shown in the app for this PHP configuration.\n";
        } elsif ($text =~ /^[ \t]*open_basedir[ \t]*=[ \t]*(?!(?:""|'')[ \t]*(?:;|$))[^\s;]+/mi) {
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
        my $value = qr/"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|(?:\\.|[^ \t\n"'\\])+/;
        $text =~ s{(^[ \t]*FastCgiServer[ \t]+(["']?)/Applications/MAMP/fcgi-bin/php\.fcgi\2(?:[ \t]+[^\n]*)?$)}{
            my $line = $1;
            if ($line =~ /[ \t]-initial-env[ \t]+["']?PATH=/) {
                $line =~ s{([ \t]-initial-env[ \t]+)(PATH=$value|(?=["']PATH=)$value)(?=[ \t]|$)}{$1 . extend_assignment($2, $ffmpeg)}ge
                    or die "Cannot safely edit FastCGI PATH in $source\n";
            } else {
                $line .= " -initial-env PATH=$default";
            }
            $line;
        }gme;
        $text =~ s{(^[ \t]*<Directory[ \t]+(["']?)/Applications/MAMP/fcgi-bin/?\2>[ \t]*\n)(.*?)(^[ \t]*</Directory>)}{
            my ($start, $contents, $end) = ($1, $3, $4);
            if ($contents =~ /^[ \t]*SetEnv[ \t]+PATH(?:[ \t]|$)/mi) {
                $contents =~ s{(^[ \t]*SetEnv[ \t]+PATH[ \t]+)($value)(?=[ \t]|$)}{$1 . extend_path($2, $ffmpeg)}gme
                    or die "Cannot safely edit SetEnv PATH in $source\n";
            } else {
                $contents = "        SetEnv PATH $default\n" . $contents;
            }
            $start . $contents . $end;
        }msge;
    }
} elsif ($kind eq 'nginx') {
    my ($upload) = @options;
    if ($upload eq 'yes') {
        my @lines = split /\n/, $text, -1;
        my ($http_depth, $depth, $http_line, $has_limit) = (undef, 0, undef, 0);
        my $pending_http = 0;
        for my $index (0 .. $#lines) {
            my $line = $lines[$index];
            if (!$depth && $line =~ /^\s*http\s*(?:#.*)?$/) {
                $pending_http = 1;
                next;
            }
            next if $pending_http && $line =~ /^\s*(?:#.*)?$/;
            if (!$depth && ($line =~ /^\s*http\s*\{\s*(?:#.*)?$/ ||
                            ($pending_http && $line =~ /^\s*\{\s*(?:#.*)?$/))) {
                die "Multiple nginx http blocks in $source\n" if defined $http_line;
                $http_depth = $depth + 1;
                $http_line = $index;
            }
            $pending_http = 0;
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
print {$result} $text or die "Cannot write $output: $!\n";
close $result or die "Cannot save $output: $!\n";
