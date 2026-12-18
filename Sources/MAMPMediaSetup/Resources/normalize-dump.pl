use strict;
use warnings;

my ($hint, $destination, $path)=@ARGV;
my $input;
if ($path eq '-') {
    $input = \*STDIN;
    binmode $input, ':raw' or die "Cannot read the dump stream: $!\n";
} else {
    open $input, '<:raw', $path or die "Cannot open the dump: $!\n";
}
binmode STDOUT, ':raw' or die "Cannot write the dump stream: $!\n";
my $identifier=qr/\x60(?:\x60\x60|[^\x60])+\x60|[A-Za-z0-9_\$]+/;
my $account=qr/\x60(?:\x60\x60|[^\x60])*\x60|'(?:''|[^'])*'|[A-Za-z0-9_\$.%:\-]+/;
my ($source, $state, $line_number)=('', '', 0);
my $after_dot = 0;
my $quoted_destination = $destination;
$quoted_destination =~ s/\x60/\x60\x60/g;
$quoted_destination = "\x60$quoted_destination\x60";

sub unquote_name {
    my ($name)=@_;
    if ($name =~ s/^\x60(.*)\x60$/$1/s) {
        $name =~ s/\x60\x60/\x60/g;
    }
    return $name;
}

while (1) {
    $! = 0;
    my $line = <$input>;
    unless (defined $line) {
        die "Could not read the SQL dump: $!\n" if $!;
        last;
    }
    ++$line_number;
    $line =~ s/^\xEF\xBB\xBF// if $line_number == 1;
    if ($state eq '') {
        if ($line =~ /^\s*(?:(?:CREATE|DROP)\s+(?:DATABASE|SCHEMA)\s+(?:\/\*!\d+\s+IF\s+(?:NOT\s+)?EXISTS\s*\*\/\s+|IF\s+(?:NOT\s+)?EXISTS\s+)?($identifier)(?:\s+(?:\/\*![^\n]*?\*\/|[^;]+))*|USE\s+($identifier)\s*)\s*;[ \t]*(?:(?:--(?=\s)|\#)[^\r\n]*)?\s*$/i) {
            my $named=unquote_name(defined($1) ? $1 : $2);
            die "This file declares more than one database. Export a single database and retry.\n"
                if length($source) && $source ne $named;
            $source=$named;
            next;
        }

        # GTID and binary-log settings are server-specific dump headers.
        next if $line =~ /^\s*SET\s+(?:\@\@(?:GLOBAL|SESSION)\.(?:GTID_PURGED|SQL_LOG_BIN)|\@MYSQLDUMP_TEMP_LOG_BIN)\s*=/i;

        # Rebind explicit MySQL dump definers to the scoped import account.
        $line =~ s{^(\s*(?:(?:/\*!\d+\s+)?CREATE(?:\s+OR\s+REPLACE)?(?:\s*\*/\s*|\s+))?/\*!\d+\s+)DEFINER\s*=\s*$account\s*\@\s*$account\s*}{$1}i;
        $line =~ s{^(\s*(?:/\*!\d+\s+)?CREATE(?:\s+OR\s+REPLACE)?\s+)DEFINER\s*=\s*$account\s*\@\s*$account\s+}{$1}i;
        $line =~ s{/\*!\d+\s*\*/}{} if $line =~ /^\s*\/\*!\d+\s+CREATE/i;
    }
    my $original=length($source) ? $source : $hint;
    my $output='';
    pos($line)=0;
    while ((pos($line) // 0) < length($line)) {
        if ($state eq 'comment') {
            if ($line =~ /\G(.*?\*\/)/gcs) { $output.=$1; $state=''; }
            else { $output.=substr($line,pos($line)); last; }
        } elsif ($state ne '') {
            # Consume one run or escape at a time. A repeated alternation over
            # the entire value hits Perl's recursion limit on large SQL rows.
            my $quote=quotemeta($state);
            if ($line =~ /\G([^\\$quote]+|\\.|$quote$quote|$quote|\\)/gcs) {
                $output.=$1;
                $state='' if $1 eq $state;
            } else { die "Could not read quoted SQL at line $line_number.\n"; }
        } elsif ($line =~ /\G(\#.*|--(?=\s).*|\/\*(?![!]|M!))/gcs) {
            $output.=$1;
            if ($1 eq '/*') { $state='comment'; }
            else { last; }
        } elsif ($line =~ /\G((?:\x60(?:\x60\x60|[^\x60])+\x60)|(?:[A-Za-z0-9_\$]+))(?=\s*\.)/gc) {
            my $token=$1;
            # Numeric schema names must be quoted. A bare number before a
            # period is part of a decimal literal, even if it matches the name.
            # In schema.table.column only the first component is a schema.
            $output.=!$after_dot && length($original) && $token !~ /^\d+$/ && unquote_name($token) eq $original
                ? $quoted_destination : $token;
            $after_dot=0;
        } elsif ($line =~ /\G(['"\x60])/gc) {
            $output.=$1; $state=$1; $after_dot=0;
        } elsif ($line =~ /\G([^'"\x60#\/\-A-Za-z0-9_\$]+|[A-Za-z0-9_\$]+|.)/gcs) {
            my $token=$1;
            $output.=$token;
            $after_dot=($1 eq '.') if $token =~ /(\S)\s*\z/;
        } else { die "The SQL file could not be read at line $line_number.\n"; }
    }
    print $output or die "Could not write the normalized SQL: $!\n";
}
die "The SQL dump ended inside a quoted value or comment.\n" if $state ne '';
close STDOUT or die "Could not finish writing the normalized SQL: $!\n";
