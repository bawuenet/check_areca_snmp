#!/bin/bash

# Nagios plugin for Areca RAID controller hardware via SNMP
# Supports ARC-1680+ controllers and newer
# Author: Andreas Thienemann <andreas@bawue.net>

STATE_OK=0
STATE_WARNING=1
STATE_CRITICAL=2
STATE_UNKNOWN=3

HOST=""
COMMUNITY="public"
SNMPVER="2c"

# Voltage nominal values (in volts)
declare -A VOL_NOMINAL=(
  ["12V"]=12.0
  ["5V"]=5.0
  ["3.3V"]=3.3
  ["DDR-II_1.8V"]=1.8
  ["PCI-E_1.8V"]=1.8
  ["CPU_1.8V"]=1.8
  ["CPU_1.2V"]=1.2
  ["DDR-II_0.9V"]=0.9
)

# Thresholds
VOLT_WARN_PCT=5
VOLT_CRIT_PCT=10

# CPU / controller temp thresholds
# The ARC-1680 have a Intel IOP348 I/O Processor according to their manual.
# According to CPU datasheet, this CPU can withstand up to T_case = 100 Celcius
CPU_WARN=80
CPU_CRIT=85
# 2026-APR-26: increased both values by 3 kelvin to avoid flapping
# 2026-MAY-28: increased from 65/69 to 70/75
CTRL_WARN=70
CTRL_CRIT=75

# Fan thresholds
FAN_WARN=1000  # warning if below this RPM
FAN_CRIT=0     # critical if 0 RPM

# Battery thresholds (%)
BAT_WARN=60
BAT_CRIT=30

usage() {
  echo "Usage: $0 -H <host> [-C community]"
  exit $STATE_UNKNOWN
}

# Helpers
strip_quotes() {
  echo "$1" | tr -d "\"'"
}

strip_number() {
  echo "$1" | tr -cd '0-9'
}

normalize_label() {
  echo "$1" \
    | tr -d "\"'" \
    | sed -e 's/[[:space:]]\+/ /g' \
          -e 's/ +/_/g' \
          -e 's/_\+/_/g' \
    | tr -cd 'A-Za-z0-9_.-'
}

# Parse options
while getopts "H:C:" opt; do
  case $opt in
    H) HOST="$OPTARG" ;;
    C) COMMUNITY="$OPTARG" ;;
    *) usage ;;
  esac
done

[ -z "$HOST" ] && usage

STATUS=$STATE_OK
MSG=""
PERFDATA=""

snmpcmd="snmptable -m+ALL -v $SNMPVER -c $COMMUNITY -CH -Cl -Cf ';'"

############################
# Voltages + Battery
############################
#VOL_OUT=$($snmpcmd "$HOST" hwControllerBoardVolTable 2>/dev/null)
VOL_OUT=$($snmpcmd "$HOST" .1.3.6.1.4.1.18928.1.2.2.1.8 2>/dev/null)
if [ $? -ne 0 ]; then
  echo "UNKNOWN - SNMP query failed (voltage table)"
  exit $STATE_UNKNOWN
fi

while IFS=";" read -r idx name value; do
  [ -z "$idx" ] && continue

  name=$(normalize_label "$name")
  value=$(strip_number "$value")

  if [[ "$name" == *Battery* ]]; then
    if [ "$value" -le "$BAT_CRIT" ]; then
      STATUS=$STATE_CRITICAL
      MSG+="Battery ${value}% "
    elif [ "$value" -le "$BAT_WARN" ] && [ $STATUS -lt $STATE_WARNING ]; then
      STATUS=$STATE_WARNING
      MSG+="Battery ${value}% "
    fi
    PERFDATA+="battery=${value}% "
  else
    volts=$(awk "BEGIN { printf \"%.3f\", $value / 1000 }")

    # Check thresholds if nominal is known
    nominal=${VOL_NOMINAL[$name]}
    if [ -n "$nominal" ]; then
      low_warn=$(awk "BEGIN { printf \"%.3f\", $nominal*(1-$VOLT_WARN_PCT/100) }")
      high_warn=$(awk "BEGIN { printf \"%.3f\", $nominal*(1+$VOLT_WARN_PCT/100) }")
      low_crit=$(awk "BEGIN { printf \"%.3f\", $nominal*(1-$VOLT_CRIT_PCT/100) }")
      high_crit=$(awk "BEGIN { printf \"%.3f\", $nominal*(1+$VOLT_CRIT_PCT/100) }")

      cmp=$(awk "BEGIN { if ($volts < $low_crit || $volts > $high_crit) print 2; else if ($volts < $low_warn || $volts > $high_warn) print 1; else print 0 }")
      if [ "$cmp" -eq 2 ]; then
        STATUS=$STATE_CRITICAL
        MSG+="Voltage '$name' ${volts}V "
      elif [ "$cmp" -eq 1 ] && [ $STATUS -lt $STATE_WARNING ]; then
        STATUS=$STATE_WARNING
        MSG+="Voltage '$name' ${volts}V "
      fi
    fi

    PERFDATA+="${name}=${volts}V "
  fi
done <<< "$VOL_OUT"

############################
# Fans
############################
#FAN_OUT=$($snmpcmd "$HOST" hwControllerBoardFanTable 2>/dev/null)
FAN_OUT=$($snmpcmd "$HOST" .1.3.6.1.4.1.18928.1.2.2.1.9 2>/dev/null)

while IFS=";" read -r idx name rpm; do
  [ -z "$idx" ] && continue

  name=$(normalize_label "$name")
  rpm=$(strip_number "$rpm")

  if [ "$rpm" -eq "$FAN_CRIT" ]; then
    STATUS=$STATE_CRITICAL
    MSG+="Fan '$name' stopped (${rpm}rpm) "
  elif [ "$rpm" -lt "$FAN_WARN" ] && [ $STATUS -lt $STATE_WARNING ]; then
    STATUS=$STATE_WARNING
    MSG+="Fan '$name' low (${rpm}rpm) "
  fi

  PERFDATA+="${name}=${rpm}rpm "
done <<< "$FAN_OUT"

############################
# Temperatures
############################
#TEMP_OUT=$($snmpcmd "$HOST" hwControllerBoardTempTable 2>/dev/null)
TEMP_OUT=$($snmpcmd "$HOST" .1.3.6.1.4.1.18928.1.2.2.1.10 2>/dev/null)

while IFS=";" read -r idx name temp; do
  [ -z "$idx" ] && continue

  name=$(normalize_label "$name")
  temp=$(strip_number "$temp")

  if [[ "$name" == CPU* ]]; then
    warn=$CPU_WARN
    crit=$CPU_CRIT
  else
    warn=$CTRL_WARN
    crit=$CTRL_CRIT
  fi

  if [ "$temp" -ge "$crit" ]; then
    STATUS=$STATE_CRITICAL
    MSG+="Temp '$name' ${temp}C "
  elif [ "$temp" -ge "$warn" ] && [ $STATUS -lt $STATE_WARNING ]; then
    STATUS=$STATE_WARNING
    MSG+="Temp '$name' ${temp}C "
  fi

  PERFDATA+="${name}=${temp}C "
done <<< "$TEMP_OUT"

############################
# Output
############################
case $STATUS in
  0) echo "OK - All Areca hardware sensors normal | $PERFDATA" ;;
  1) echo "WARNING - $MSG | $PERFDATA" ;;
  2) echo "CRITICAL - $MSG | $PERFDATA" ;;
  *) echo "UNKNOWN - Unexpected error" ;;
esac

exit $STATUS
