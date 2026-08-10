################################################################################
# $Id: 75_Zendure.pm 00001 2026-08-10 00:00:00Z markus $
#
# FHEM module for Zendure SolarFlow devices (local zenSDK REST API)
# Fetches battery/inverter data and controls AC charge/discharge directly via
# the device's local, unauthenticated HTTP API - no cloud account required.
#
# Based on the official Zendure zenSDK documentation:
#   https://github.com/Zendure/zenSDK  (docs/en_properties.md, docs/openapi.yaml)
# and community findings on the SolarFlow 800 Pro 2, in particular:
#   https://forum.iobroker.net/topic/82263/zendure-zensdk-lokal-api-smartmode-solarflow-ac-800-pro-2/
#   https://github.com/basecubedev/ems-solarflow-api-control
#
# Supported hardware (per zenSDK docs, "Pro 2" confirmed compatible by the
# community projects above even though not yet listed by name upstream):
#   SolarFlow800, SolarFlow800 Plus, SolarFlow800 Pro, SolarFlow800 Pro 2,
#   SolarFlow1600 AC+, SolarFlow2400 AC/AC+/Pro, SmartMeter3CT
#
# This file is part of fhem.
# Fhem is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 2 of the License, or
# (at your option) any later version.
################################################################################

package main;

use strict;
use warnings;
use HttpUtils;
use JSON;
use Time::HiRes qw(gettimeofday);
use POSIX       qw(strftime);

my $ZD_VERSION      = "1.0.0";
my $ZD_MIN_INTERVAL = 5;    # seconds - lower is "sinnfrei" and destabilizes the device's tiny webserver (community finding)

# acMode: 1 = charge from AC (grid -> battery), 2 = discharge to AC (battery -> home/grid)
my %ZD_ACMODE_TEXT = ( 1 => 'charge', 2 => 'discharge' );

# packState / device-level derived state: 0 = standby, 1 = charging, 2 = discharging
my %ZD_STATE_TEXT = ( 0 => 'standby', 1 => 'charging', 2 => 'discharging' );

################################################################################
# Initialize
################################################################################

sub Zendure_Initialize {
    my ($hash) = @_;
    $hash->{DefFn}   = \&Zendure_Define;
    $hash->{UndefFn} = \&Zendure_Undef;
    $hash->{SetFn}   = \&Zendure_Set;
    $hash->{GetFn}   = \&Zendure_Get;
    $hash->{AttrFn}  = \&Zendure_Attr;
    $hash->{AttrList} =
        "interval " .
        "port " .
        "disable:1,0 " .
        "disabledForIntervals " .
        $readingFnAttributes;
    return;
}

################################################################################
# Define - define <name> Zendure <ip> [<port>]
################################################################################

sub Zendure_Define {
    my ($hash, $def) = @_;
    my @a = split /\s+/, $def;
    return "Usage: define <name> Zendure <ip> [<port>]" if @a < 3;

    my $name = $a[0];
    $hash->{IP}      = $a[2];
    $hash->{PORT}    = $a[3] // 80;
    $hash->{VERSION} = $ZD_VERSION;

    RemoveInternalTimer($hash);
    readingsSingleUpdate($hash, 'state', 'initializing', 1);
    InternalTimer(gettimeofday() + 2, \&Zendure_UpdateData, $hash);
    return;
}

################################################################################
# Undef
################################################################################

sub Zendure_Undef {
    my ($hash) = @_;
    RemoveInternalTimer($hash);
    return;
}

################################################################################
# Set
################################################################################

sub Zendure_Set {
    my ($hash, $name, $cmd, @args) = @_;

    my $usage = "Unknown argument " . ($cmd // '') . ", choose one of "
        . "update:noArg chargeAC dischargeAC stop:noArg socSet minSoc "
        . "gridReverse:0,1,2 smartMode:0,1 sn raw";

    return $usage unless defined $cmd;

    return Zendure_UpdateData($hash) if $cmd eq 'update';

    if ($cmd eq 'sn') {
        return "Usage: set $name sn <serial number>" unless @args;
        $hash->{SN} = $args[0];
        Log3($name, 3, "$name: serial number manually set to $args[0]");
        return;
    }

    # Everything below writes to the device and therefore needs the serial
    # number. Unknown commands (including the '?' that FHEMWEB sends to build
    # its dropdown) must fall through to $usage *before* that check, otherwise
    # the command list is unavailable until the first successful poll.
    my %writeCmds = map { $_ => 1 }
        qw(chargeAC dischargeAC stop socSet minSoc gridReverse smartMode raw);
    return $usage unless $writeCmds{$cmd};

    return "Zendure: serial number not yet known - wait for the first "
         . "successful update or set it manually: set $name sn <SN>"
        unless $hash->{SN};

    if ($cmd eq 'chargeAC') {
        return "Usage: set $name chargeAC <watt, >=0>"
            unless @args && $args[0] =~ /^\d+$/;
        return Zendure_WriteProperty($hash, { acMode => 1, inputLimit => $args[0] + 0, outputLimit => 0 });
    }

    if ($cmd eq 'dischargeAC') {
        return "Usage: set $name dischargeAC <watt, >=0>"
            unless @args && $args[0] =~ /^\d+$/;
        return Zendure_WriteProperty($hash, { acMode => 2, outputLimit => $args[0] + 0, inputLimit => 0 });
    }

    if ($cmd eq 'stop') {
        return Zendure_WriteProperty($hash, { inputLimit => 0, outputLimit => 0 });
    }

    # socSet/minSoc are given in percent here and converted to whatever unit
    # the device uses (see ZD_SocFactor) - the raw property is in 0.1 % on
    # current firmwares, so a plain "95" would otherwise mean 9.5 %.
    if ($cmd eq 'socSet') {
        return "Usage: set $name socSet <70-100> (percent)"
            unless @args && $args[0] =~ /^\d+$/ && $args[0] >= 70 && $args[0] <= 100;
        return Zendure_WriteProperty($hash,
            { socSet => $args[0] * ZD_SocFactor($hash) });
    }

    if ($cmd eq 'minSoc') {
        return "Usage: set $name minSoc <0-50> (percent)"
            unless @args && $args[0] =~ /^\d+$/ && $args[0] >= 0 && $args[0] <= 50;
        return Zendure_WriteProperty($hash,
            { minSoc => $args[0] * ZD_SocFactor($hash) });
    }

    if ($cmd eq 'gridReverse') {
        return "Usage: set $name gridReverse <0|1|2>"
            unless @args && $args[0] =~ /^[012]$/;
        return Zendure_WriteProperty($hash, { gridReverse => $args[0] + 0 });
    }

    if ($cmd eq 'smartMode') {
        return "Usage: set $name smartMode <0|1>"
            unless @args && $args[0] =~ /^[01]$/;
        return Zendure_WriteProperty($hash, { smartMode => $args[0] + 0 });
    }

    if ($cmd eq 'raw') {
        return "Usage: set $name raw <json object of properties, e.g. {\"acMode\":2,\"outputLimit\":300}>"
            unless @args;
        my $json = eval { JSON->new->utf8(0)->decode(join(' ', @args)) };
        return "Zendure: invalid JSON - $@" if $@ || ref($json) ne 'HASH';
        return "Zendure: raw expects a flat object of scalar values"
            if grep { ref $json->{$_} } keys %$json;
        return Zendure_WriteProperty($hash, $json);
    }

    return $usage;
}

################################################################################
# Get
################################################################################

sub Zendure_Get {
    my ($hash, $name, $cmd) = @_;
    my $usage = "Unknown argument " . ($cmd // '')
              . ", choose one of update:noArg raw:noArg";
    return $usage unless defined $cmd;
    return Zendure_UpdateData($hash) if $cmd eq 'update';
    return $hash->{'.lastjson'} // 'no data received yet' if $cmd eq 'raw';
    return $usage;
}

################################################################################
# Attr
################################################################################

sub Zendure_Attr {
    my ($cmd, $name, $attr, $val) = @_;
    my $hash = $defs{$name};
    return unless $hash;

    if ($attr eq 'disable') {
        # Remove first in both branches - otherwise re-enabling adds a second
        # timer next to the one already pending and doubles the poll rate.
        RemoveInternalTimer($hash);
        if ($cmd eq 'set' && $val) {
            readingsSingleUpdate($hash, 'state', 'disabled', 1);
        } else {
            InternalTimer(gettimeofday() + 1, \&Zendure_UpdateData, $hash);
        }
    }
    if ($attr eq 'interval' && $cmd eq 'set') {
        return "interval must be an integer >= $ZD_MIN_INTERVAL seconds "
             . "(the device's local webserver becomes unstable when polled "
             . "more aggressively)"
            unless defined($val) && $val =~ /^\d+$/ && $val >= $ZD_MIN_INTERVAL;
        RemoveInternalTimer($hash, \&Zendure_UpdateData);
        InternalTimer(gettimeofday() + $val, \&Zendure_UpdateData, $hash);
    }
    return;
}

################################################################################
# Internal helpers
################################################################################

sub ZD_BaseURL {
    my ($hash) = @_;
    # The port attribute overrides the one given in define (same behaviour as
    # 73_Plenticore.pm) - without this the documented attribute would be dead.
    my $port = AttrVal($hash->{NAME}, 'port', $hash->{PORT} // 80);
    return "http://$hash->{IP}:$port";
}

# Compare a reading against a value that is about to be sent as JSON.
#
# Deliberately takes its arguments by copy: interpolating the outgoing value
# into a string (as in "$newVal") would set Perl's string flag on that scalar,
# after which JSON encodes the number as "800" instead of 800 - and the API
# documents these properties as integers. @_ aliases the caller's scalars, so
# the copies in ($a, $b) are what keeps the original untouched.
sub ZD_SameValue {
    my ($a, $b) = @_;
    return 0 unless defined($a) && defined($b);
    return $a eq $b ? 1 : 0;
}

# Enclosure temperature from the raw hyperTmp property.
#
# The zenSDK reference lists no unit for hyperTmp, so the encoding was derived
# from readings of a real SolarFlow 800 Pro 2, 18 minutes apart:
#
#   hyperTmp 3111 -> (3111 - 2731) / 10 = 38.0 C     maxTemp 3011 -> 28.0 C
#   hyperTmp 3121 -> (3121 - 2731) / 10 = 39.0 C     maxTemp 3031 -> 30.0 C
#
# All four values satisfy raw = degrees * 10 + 2731 exactly, i.e. hyperTmp uses
# the same 0.1 Kelvin encoding as the documented pack sensor maxTemp. Reading
# it as 0.01 C would instead give 31.11 / 31.21 C - fractions no sensor
# produces, and (raw - 2731) landing on a multiple of 10 twice by chance is a
# 1:100 coincidence. The absolute values agree too: an enclosure at 38-39 C
# while the cells sit at 30 C and ~400 W are being converted is normal self
# heating, whereas 31.2 C would imply almost no losses at all.
#
# Field reports exist of devices returning e.g. 5000 for 50 C (0.01 C units).
# 0.1 Kelvin would turn that into 226.9 C, so fall back to /100 whenever the
# Kelvin reading leaves the range an enclosure could plausibly be in.
sub ZD_EnclosureTemp {
    my ($raw) = @_;
    my $v      = ZD_Num($raw);
    my $kelvin = ($v - 2731) / 10;
    return $kelvin if $kelvin >= -20 && $kelvin <= 100;
    return $v / 100;
}

# socSet/minSoc scaling factor.
#
# The zenSDK property reference documents both as plain percent (socSet 70-100,
# minSoc 0-50), but a real SolarFlow 800 Pro 2 reports socSet=1000 for 100 %
# and minSoc=100 for 10 % - i.e. units of 0.1 %. Rather than hard-coding either
# variant, derive it from what the device actually reports: a percentage can
# never exceed 100, and minSoc is capped at 50 %, so larger values prove the
# tenth-percent encoding. Firmwares that really use percent keep working.
sub ZD_SocFactor {
    my ($hash) = @_;
    my $name = $hash->{NAME};
    return 10 if ZD_Num(ReadingsVal($name, 'socSet', 0)) > 100;
    return 10 if ZD_Num(ReadingsVal($name, 'minSoc', 0)) > 50;
    return 1;
}

# Numeric coercion for values coming straight from the device's JSON.
# All properties are documented as integers, but a firmware quirk returning
# e.g. "" or "n/a" would otherwise trigger "isn't numeric" warnings in every
# sprintf below and spam the log.
sub ZD_Num {
    my ($v, $default) = @_;
    $default //= 0;
    return $default unless defined($v) && !ref($v);
    return $v =~ /^\s*-?\d+(?:\.\d+)?\s*$/ ? $v + 0 : $default;
}

sub ZD_IsDisabled {
    my ($hash) = @_;
    return IsDisabled($hash->{NAME});
}

# Effective poll interval. Clamped here as well as validated in Zendure_Attr,
# so a value restored from an old config can never undercut the minimum.
sub ZD_Interval {
    my ($hash) = @_;
    my $i = ZD_Num(AttrVal($hash->{NAME}, 'interval', 30), 30);
    return $i < $ZD_MIN_INTERVAL ? $ZD_MIN_INTERVAL : $i;
}

sub ZD_ScheduleUpdate {
    my ($hash) = @_;
    RemoveInternalTimer($hash, \&Zendure_UpdateData);
    InternalTimer(gettimeofday() + ZD_Interval($hash), \&Zendure_UpdateData, $hash);
}

################################################################################
# UpdateData - GET /properties/report
################################################################################

sub Zendure_UpdateData {
    my ($hash) = @_;
    my $name = $hash->{NAME};

    if (ZD_IsDisabled($hash)) {
        Log3($name, 5, "$name: disabled, skipping update");
        # Keep the timer chain alive for disabledForIntervals - there is no
        # event when such a window ends, so polling would never resume.
        # A hard 'disable 1' is handled in Zendure_Attr and must stay stopped.
        ZD_ScheduleUpdate($hash) unless AttrVal($name, 'disable', 0);
        return;
    }
    RemoveInternalTimer($hash, \&Zendure_UpdateData);

    $hash->{SOURCE} = ZD_BaseURL($hash) . '/properties/report';
    Log3($name, 5, "$name: fetching properties/report");

    HttpUtils_NonblockingGet({
        url      => ZD_BaseURL($hash) . '/properties/report',
        timeout  => 10,
        hash     => $hash,
        method   => 'GET',
        header   => "Accept: application/json",
        callback => \&Zendure_UpdateDataCb,
    });
    return;
}

sub Zendure_UpdateDataCb {
    my ($param, $err, $data) = @_;
    my $hash = $param->{hash};
    my $name = $hash->{NAME};
    my $code = $param->{code} // 0;

    $hash->{API_LAST_MSG} = $code;

    if ($err || $code >= 400 || !$data) {
        Log3($name, 2, "$name: properties/report error (HTTP $code): " . ($err // 'no data'));
        readingsSingleUpdate($hash, 'state', "error: " . ($err || "HTTP $code"), 1);
        ZD_ScheduleUpdate($hash);
        return;
    }

    my $json = eval { JSON->new->utf8(0)->decode($data) };
    if ($@ || ref($json) ne 'HASH' || ref($json->{properties}) ne 'HASH') {
        Log3($name, 2, "$name: properties/report JSON error: " . ($@ || 'unexpected structure'));
        readingsSingleUpdate($hash, 'state', 'json error', 1);
        ZD_ScheduleUpdate($hash);
        return;
    }

    $hash->{'.lastjson'} = $data;

    if (!$hash->{SN} && defined($json->{sn}) && !ref($json->{sn}) && $json->{sn} ne '') {
        $hash->{SN} = $json->{sn};
        Log3($name, 3, "$name: serial number auto-detected: $hash->{SN}");
    }
    $hash->{PRODUCT} = $json->{product}
        if defined($json->{product}) && !ref($json->{product});

    my $p = $json->{properties};

    readingsBeginUpdate($hash);

    for my $key (sort keys %$p) {
        my $v = $p->{$key};
        next unless defined $v;
        if (ref $v) {
            # Keep readings readable instead of storing "HASH(0x...)" should a
            # firmware return a boolean or a nested structure for a property.
            $v = JSON::is_bool($v) ? ($v ? 1 : 0)
                                   : JSON->new->canonical->encode($v);
        }
        readingsBulkUpdate($hash, $key, $v);
    }

    # ── Derived / human-readable readings ───────────────────────────────────
    if (defined $p->{acMode}) {
        readingsBulkUpdate($hash, 'acMode_text', $ZD_ACMODE_TEXT{ $p->{acMode} } // 'unknown');
    }
    if (defined $p->{packState}) {
        readingsBulkUpdate($hash, 'packState_text', $ZD_STATE_TEXT{ $p->{packState} } // 'unknown');
    }
    if (defined $p->{hyperTmp}) {
        readingsBulkUpdate($hash, 'Temp_Enclosure',
            sprintf('%.1f', ZD_EnclosureTemp($p->{hyperTmp})));
    }
    # BatVolt is documented as 0.01 V (a real device reports 5124 = 51.24 V)
    if (defined $p->{BatVolt}) {
        readingsBulkUpdate($hash, 'BatVolt_V',
            sprintf('%.2f', ZD_Num($p->{BatVolt}) / 100));
    }

    # socSet/minSoc in percent - the raw properties are in 0.1 % on current
    # firmwares (socSet=1000 means 100 %), which is useless in a dashboard.
    my $socFactor = (ZD_Num($p->{socSet}) > 100 || ZD_Num($p->{minSoc}) > 50) ? 10 : 1;
    readingsBulkUpdate($hash, 'socSet_pct',
        sprintf('%.0f', ZD_Num($p->{socSet}) / $socFactor)) if defined $p->{socSet};
    readingsBulkUpdate($hash, 'minSoc_pct',
        sprintf('%.0f', ZD_Num($p->{minSoc}) / $socFactor)) if defined $p->{minSoc};

    # ── Battery packs ────────────────────────────────────────────────────────
    my @packs = ref($json->{packData}) eq 'ARRAY' ? @{ $json->{packData} } : ();
    readingsBulkUpdate($hash, 'packCount', scalar @packs);
    my $i = 1;
    for my $pack (@packs) {
        # batcur is transported as a raw uint8_t[2] container holding a 16-bit
        # two's complement value (zenSDK docs, "Battery Current Conversion").
        # Without the signed conversion a discharge current of -50 A would be
        # reported as 6503.6 A.
        my $cur = ZD_Num($pack->{batcur});
        $cur -= 65536 if $cur > 32767;

        readingsBulkUpdate($hash, "pack${i}_sn",           $pack->{sn} // '');
        readingsBulkUpdate($hash, "pack${i}_soc",          ZD_Num($pack->{socLevel}));
        readingsBulkUpdate($hash, "pack${i}_state",        ZD_Num($pack->{state}));
        readingsBulkUpdate($hash, "pack${i}_state_text",   $ZD_STATE_TEXT{ $pack->{state} // -1 } // 'unknown');
        readingsBulkUpdate($hash, "pack${i}_power",        ZD_Num($pack->{power}));
        # totalVol is 0.01 V despite the docs listing plain V - a real pack
        # reports 5110, and the device's own BatVolt (documented as 0.01 V)
        # agrees at 5124, so both describe the same ~51 V.
        readingsBulkUpdate($hash, "pack${i}_voltage",      sprintf('%.2f', ZD_Num($pack->{totalVol}) / 100));
        readingsBulkUpdate($hash, "pack${i}_current",      sprintf('%.1f', $cur / 10));
        readingsBulkUpdate($hash, "pack${i}_temp",         sprintf('%.1f', (ZD_Num($pack->{maxTemp}, 2731) - 2731) / 10));
        readingsBulkUpdate($hash, "pack${i}_maxCellVolt",  sprintf('%.2f', ZD_Num($pack->{maxVol}) / 100));
        readingsBulkUpdate($hash, "pack${i}_minCellVolt",  sprintf('%.2f', ZD_Num($pack->{minVol}) / 100));
        readingsBulkUpdate($hash, "pack${i}_softVersion",  $pack->{softVersion} // 0);
        $i++;
    }

    my $ts = strftime('%Y-%m-%d %H:%M:%S', localtime());
    readingsBulkUpdate($hash, 'lastUpdate', $ts);

    my $soc     = ZD_Num($p->{electricLevel});
    my $acMode  = ZD_Num($p->{acMode});
    my $homeP   = ZD_Num($p->{outputHomePower});
    my $solarP  = ZD_Num($p->{solarInputPower});
    my $gridP   = ZD_Num($p->{gridInputPower});
    my $inLim   = ZD_Num($p->{inputLimit});
    my $outLim  = ZD_Num($p->{outputLimit});

    # Effective mode, not just acMode: a device charging with acMode=1 keeps
    # its outputLimit set (a real unit reports in=500 / out=200 while
    # charging), so only the limit matching the current direction is relevant.
    my $modeTxt = ($acMode == 1 && $inLim  > 0) ? sprintf('Laden %dW',    $inLim)
                : ($acMode == 2 && $outLim > 0) ? sprintf('Entladen %dW', $outLim)
                :                                 'Standby';

    my $state = sprintf('SoC: %d%% | %s | Haus: %dW | Solar: %dW | Netz: %dW',
        $soc, $modeTxt, $homeP, $solarP, $gridP);
    readingsBulkUpdate($hash, 'state', $state);

    readingsEndUpdate($hash, 1);

    $hash->{API_LAST_RES} = int(gettimeofday());
    $hash->{NEXT}         = FmtDateTime(gettimeofday() + ZD_Interval($hash));

    Log3($name, 5, "$name: readings updated - $state");
    ZD_ScheduleUpdate($hash);
    return;
}

################################################################################
# WriteProperty - POST /properties/write
#
# Skips properties whose requested value already matches the last known
# reading, so that automations (e.g. a notify reacting to another device's
# SoC every update cycle) can simply re-assert their desired target state on
# every run without causing redundant HTTP calls / flash writes on the device.
# Note: per community findings, acMode changes are written to flash even with
# smartMode=1 - avoid switching acMode more often than necessary.
################################################################################

sub Zendure_WriteProperty {
    my ($hash, $propsRef) = @_;
    my $name = $hash->{NAME};

    return "Zendure: no serial number known yet - wait for the first successful update"
        unless $hash->{SN};

    my %toSend;
    for my $key (keys %$propsRef) {
        my $newVal = $propsRef->{$key};
        my $curVal = ReadingsVal($name, $key, undef);
        if (defined($curVal) && ZD_SameValue($curVal, $newVal)) {
            Log3($name, 4, "$name: WriteProperty - skip $key (unchanged)");
            next;
        }
        $toSend{$key} = $newVal;
    }

    unless (%toSend) {
        Log3($name, 4, "$name: WriteProperty - nothing changed, skipping HTTP call");
        return;
    }

    # Copy each value before interpolating it - see ZD_SameValue: stringifying
    # the values in %toSend here would make JSON encode them as "800" instead
    # of 800 further down.
    Log3($name, 3, "$name: WriteProperty - " .
        join(', ', map { my $v = $toSend{$_}; "$_=$v" } sort keys %toSend));

    HttpUtils_NonblockingGet({
        url      => ZD_BaseURL($hash) . '/properties/write',
        timeout  => 10,
        hash     => $hash,
        method   => 'POST',
        header   => "Content-Type: application/json",
        # canonical => stable key order, so the request is reproducible in the
        # log instead of varying per FHEM process (Perl randomises hash order)
        data     => JSON->new->utf8(0)->canonical
                        ->encode({ sn => $hash->{SN}, properties => \%toSend }),
        toSend   => \%toSend,
        callback => \&Zendure_WritePropertyCb,
    });
    return;
}

sub Zendure_WritePropertyCb {
    my ($param, $err, $data) = @_;
    my $hash = $param->{hash};
    my $name = $hash->{NAME};
    my $code = $param->{code} // 0;

    if ($err || $code >= 400) {
        Log3($name, 2, "$name: properties/write error (HTTP $code): " . ($err // $data // ''));
        return;
    }

    Log3($name, 4, "$name: properties/write OK (HTTP $code): " . ($data // ''));

    # Optimistically reflect the written values immediately, then confirm
    # against the device with a fresh poll shortly after.
    my $toSend = $param->{toSend} // {};
    if (%$toSend) {
        readingsBeginUpdate($hash);
        for my $key (keys %$toSend) {
            readingsBulkUpdate($hash, $key, $toSend->{$key});
        }
        readingsBulkUpdate($hash, 'lastWrite', strftime('%Y-%m-%d %H:%M:%S', localtime()));
        readingsEndUpdate($hash, 1);
    }

    RemoveInternalTimer($hash, \&Zendure_UpdateData);
    InternalTimer(gettimeofday() + 3, \&Zendure_UpdateData, $hash);
    return;
}

1;

=pod
=item device
=item summary FHEM module for Zendure SolarFlow devices (local zenSDK REST API)
=item summary_DE FHEM-Modul fuer Zendure SolarFlow Geraete (lokale zenSDK REST-API)

=begin html

<a name="Zendure"></a>
<h3>Zendure</h3>

<p>Fetches battery/inverter data from a <b>Zendure SolarFlow</b> device (e.g.
SolarFlow 800 Pro 2) and controls AC charge/discharge directly via the
device's local <b>zenSDK</b> HTTP API. No cloud account, no login, no extra
CPAN modules beyond <code>JSON</code> and <code>HttpUtils</code> (FHEM-internal).</p>

<p>The local API must be enabled once in the Zendure app (Settings &rarr;
Integrations/HEMS &rarr; add any HEMS entry, then remove it again) - see the
module's README.md for details.</p>

<a name="Zenduredefine"></a>
<b>Define</b>
<ul>
  <code>define &lt;name&gt; Zendure &lt;ip&gt; [&lt;port&gt;]</code><br><br>
  <table>
    <tr><td><code>ip</code></td><td>IP address of the device (a static/reserved DHCP lease is strongly recommended - mDNS discovery is unreliable)</td></tr>
    <tr><td><code>port</code></td><td>HTTP port (default: 80)</td></tr>
  </table>
  The device's serial number (<code>sn</code>) is auto-detected from the first
  successful reply and does not need to be entered manually.
</ul>

<a name="Zendureset"></a>
<b>Set</b>
<ul>
  <li><code>update</code> &ndash; immediate data refresh</li>
  <li><code>chargeAC &lt;watt&gt;</code> &ndash; charge the battery from AC/grid at the given power (sets acMode=1, inputLimit=&lt;watt&gt;, outputLimit=0)</li>
  <li><code>dischargeAC &lt;watt&gt;</code> &ndash; discharge the battery to AC/home at the given power (sets acMode=2, outputLimit=&lt;watt&gt;, inputLimit=0)</li>
  <li><code>stop</code> &ndash; stop AC charge/discharge (inputLimit=0, outputLimit=0)</li>
  <li><code>socSet &lt;70-100&gt;</code> &ndash; target state of charge, in percent</li>
  <li><code>minSoc &lt;0-50&gt;</code> &ndash; minimum state of charge, in percent</li>
  <li><code>gridReverse &lt;0|1|2&gt;</code> &ndash; reverse/feed-in flow control</li>
  <li><code>smartMode &lt;0|1&gt;</code> &ndash; 1 = inputLimit/outputLimit are written to RAM only (recommended for frequent automation writes), 0 = written to flash</li>
  <li><code>sn &lt;serial&gt;</code> &ndash; manually set the device serial number (only needed if auto-detection fails)</li>
  <li><code>raw &lt;json&gt;</code> &ndash; write arbitrary properties, e.g. <code>{"acMode":2,"outputLimit":300}</code></li>
</ul>
<p>Properties are only written to the device if their value actually differs
from the last known reading - automations can safely re-assert their target
state on every run without causing redundant HTTP calls or flash writes.</p>

<a name="Zendureget"></a>
<b>Get</b>
<ul>
  <li><code>update</code> &ndash; immediate data refresh</li>
  <li><code>raw</code> &ndash; last raw JSON response from /properties/report</li>
</ul>

<a name="Zendureattr"></a>
<b>Attributes</b>
<ul>
  <li><code>interval</code> &ndash; poll interval in seconds (default: 30, minimum: 5)</li>
  <li><code>port</code> &ndash; HTTP port override (default: 80)</li>
  <li><code>disable</code> &ndash; disable all polling (1/0)</li>
  <li><code>disabledForIntervals</code> &ndash; pause polling in time ranges</li>
</ul>

<a name="Zendurereadings"></a>
<b>Readings</b>
<ul>
  <li>All properties returned by <code>/properties/report</code> are written 1:1 as readings, e.g. <code>electricLevel</code> (SoC %), <code>acMode</code>, <code>inputLimit</code>, <code>outputLimit</code>, <code>outputHomePower</code>, <code>gridInputPower</code>, <code>solarInputPower</code>, <code>packInputPower</code>, <code>outputPackPower</code> - see the Zendure zenSDK property reference for the full list</li>
  <li><code>acMode_text</code> / <code>packState_text</code> &ndash; human-readable mode/state</li>
  <li><code>socSet_pct</code> / <code>minSoc_pct</code> &ndash; target/minimum state of charge in percent. The raw <code>socSet</code>/<code>minSoc</code> properties are in units of 0.1&nbsp;% on current firmwares (a device reports <code>socSet=1000</code> for 100&nbsp;%), so use these derived readings in dashboards and logs</li>
  <li><code>Temp_Enclosure</code> &ndash; enclosure temperature (&deg;C), converted from the raw <code>hyperTmp</code> property (0.1&nbsp;Kelvin on current firmwares)</li>
  <li><code>BatVolt_V</code> &ndash; battery voltage (V, derived from the raw 0.01&nbsp;V property)</li>
  <li><code>pack&lt;n&gt;_soc / _power / _voltage / _current / _temp / _state / _state_text</code> &ndash; per battery-pack values</li>
  <li><code>packCount</code> &ndash; number of battery packs detected</li>
  <li><code>lastUpdate / lastWrite</code> &ndash; timestamps</li>
</ul>

=end html

=cut
