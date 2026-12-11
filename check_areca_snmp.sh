#!/bin/sh
#
# Nagios check to query a network enabled Areca RAID controller
# Verifies RAIDSet state and number of Hot Spare disks present
#
# Published under the GPLv3 by Andreas Thienemann/bawue.net e.V.
#

PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin

PROGNAME=`basename $0`
PROGPATH=`echo $0 | sed -e 's,[\\/][^\\/][^\\/]*$,,'`
PROGPATH=$(dirname $0)
REVISION=`echo '$Revision: 1 $' | sed -e 's/[^0-9.]//g'`

NAMEOID=".1.3.6.1.4.1.18928.1.2.4.1.1.2"
STATEOID=".1.3.6.1.4.1.18928.1.2.4.1.1.4"
ENC_INSTALLEDOID=".1.3.6.1.4.1.18928.1.2.3.\${ENC_ID}.1.0"
ENC_STATEOID=".1.3.6.1.4.1.18928.1.2.3.\${ENC_ID}.4.1.8"
PROGRESSOID=".1.3.6.1.4.1.18928.1.2.5.1.1.6"

HOST=""
COMMUNITY="public"
MIN_SPARES=0

. $PROGPATH/utils.sh

RAID_NAMES=()
RAID_STATES=()
RAID_PROGRESS=()

print_usage() {
	echo "Usage: $PROGNAME [OPTIONS]"
	echo
	echo "Options:"
	echo "  -h, --help              Print usage instructions"
	echo "  -V, --version           Print version information"
	echo "  -m, --min-spares <num>  Set minimum_spares (default: 0)"
	echo "  -H, --host <hostname>   Set host"
	echo "  -C, --community <comm>  Set community"
	exit 1
}

print_help() {
	print_revision $PROGNAME $REVISION
	echo ""
	print_usage
	echo ""
	echo "This plugin checks raid status via SNMP on an ARECA controller."
	echo ""
	support
	exit 0
}

check_raid_state() {
	# Fetch RaidSet names from controller via SNMP
	while read -r; do
		RAID_NAMES+=("$REPLY")
	done <<< "$(snmpwalk -v 2c -c $COMMUNITY -m+$MIB -OE -Oq $HOST $NAMEOID 2>&1 | cut -d \" -f 2)"

	# Fetch RaidSet status
	while read -r; do
		RAID_STATES+=("$REPLY")
	done <<< "$(snmpwalk -v 2c -c $COMMUNITY -m+$MIB -OE -Oq -Ir $HOST $STATEOID 2>&1 | cut -d \" -f 2)"

	# Fetch VolumeSet rebuild progress
	while read -r; do
		RAID_PROGRESS+=($(bc <<< "scale=1; $REPLY/10"))
	done <<< "$(snmpwalk -v 2c -c $COMMUNITY -m+$MIB -OE -Ov -Oq -Ir $HOST $PROGRESSOID 2>&1)"

	# Sanity check, do we got the same number of names as states?
	if [ ${#RAID_NAMES[@]} -ne ${#RAID_STATES[@]} ]; then
		echo "Error fetching SNMP data"
		exit $STATE_UNKNOWN
	fi

	# Find installed enclosures and fetch states
	for ENC_ID in $(seq -w 1 8); do
		OID=$(eval echo $ENC_INSTALLEDOID)
		VAL=$(snmpget -v 2c -c $COMMUNITY -m+$MIB -OE -Ov -Oq -Ir $HOST $OID 2>&1)
		if [ "$VAL" -gt 0 ]; then
			OID=$(eval echo $ENC_STATEOID)
			while read -r; do
				ENC_STATES+=("$REPLY")
			done <<< "$(snmpwalk -v 2c -c $COMMUNITY -m+$MIB -OE -Oq -Ir $HOST $OID 2>&1 | cut -d \" -f 2)"
		fi
	done

	OK=()
	WARN=()
	CRIT=()
	ERR=()

	# Cleanup names, Areca seems to pad the names with spaces
	for i in "${!RAID_NAMES[@]}"; do
		RAID_NAMES[$i]=$(echo ${RAID_NAMES[$i]})
	done

	# Parse RaidSet states
	for i in "${!RAID_NAMES[@]}"; do
		case "${RAID_STATES[$i]}" in
			Checking|Normal)
				OK+=($i)
				;;
			Rebuilding)
				WARN+=($i)
				;;
			Timeout*)
				ERR+=($i)
				;;
			*)
				CRIT+=($i)
				;;
		esac
		case "${RAID_NAMES[$i]}" in
			Timeout*)
				ERR+=($i)
				;;
		esac
	done

	if [ ${#ERR[@]} -gt 0 ]; then
		echo "RAID UNKNOWN: "${RAID_STATES[@]}
		exit $STATE_UNKNOWN
	fi

	# Reformat name and state nicely
	STATE=()
	for i in ${!RAID_NAMES[@]}; do
		if [ $(printf %.0f ${RAID_PROGRESS[$i]}) -gt 0 ]; then
			STATE+=("${RAID_NAMES[$i]}: ${RAID_STATES[$i]} (${RAID_PROGRESS[$i]}%)" "-")
		else
			STATE+=("${RAID_NAMES[$i]}: ${RAID_STATES[$i]}" "-")
		fi
	done

	# Parse Enclosure states, count number of Hot Spares
	SPARES=0
	for i in ${!ENC_STATES[@]}; do
		if [ "${ENC_STATES[$i]}" == "Hot Spare" ]; then
			SPARES=$((SPARES + 1))
		fi
	done
	STATE+=("Hot Spares Count: ${SPARES}" "-")
	if [ "$SPARES" -lt "$MIN_SPARES" ]; then
		CRIT+=($SPARES)
	fi

	# Delete the last separator
	unset STATE[${#STATE[@]}-1]

	if [ ${#CRIT[@]} -gt 0 ]; then
		echo "RAID CRITICAL: ${STATE[@]}"
		exit $STATE_CRITICAL
	fi
	if [ ${#WARN[@]} -gt 0 ]; then
		echo "RAID WARNING: ${STATE[@]}"
		exit $STATE_WARNING
	fi
	if [ ${#OK[@]} -gt 0 ]; then
		echo "RAID OK: ${STATE[@]}"
		exit $STATE_OK
	fi
	echo "RAID UNKNOWN"
	exit $STATE_UNKNOWN
}


# Parse command line options
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            print_help
            ;;
        -V|--version)
            print_version
            ;;
        -m|--min-spares)
            shift
            MIN_SPARES="$1"
            ;;
        -H|--host)
            shift
            HOST="$1"
            ;;
        -C|--community)
            shift
            COMMUNITY="$1"
            ;;
        *)
            echo "Error: Unknown option $1"
            print_help
            ;;
    esac
    shift
done

check_raid_state
