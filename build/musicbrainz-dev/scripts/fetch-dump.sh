#!/usr/bin/env bash

set -e -o pipefail -u

DB_DUMP_DIR=/media/dbdump
SEARCH_DUMP_DIR=/media/searchdump
BASE_FTP_URL=''
BASE_DOWNLOAD_URL="$MUSICBRAINZ_BASE_DOWNLOAD_URL"
TARGET=''
DATA_USE=''
WGET_CMD=(wget)

SCRIPT_NAME=$(basename "$0")
HELP=$(cat <<EOH
Usage: $SCRIPT_NAME [<options>] <target>

Fetch dump files of the MusicBrainz Postgres database.

Targets:
  indexed       Fetch latest database's replicated tables with Solr backups available.
  replica       Fetch latest database's replicated tables only.
  sample        Fetch latest database's sample only.

Options:
  --base-download-url <url>     Specify URL of a MetaBrainz/MusicBrainz download server.
                                (Default: '$BASE_DOWNLOAD_URL')
  --base-ftp-url <url>          Specify URL of a MetaBrainz/MusicBrainz FTP server.
                                (Note: this option is deprecated and will be removed in a future release)
  --wget-options <wget options> Specify additional options to be passed to wget,
                                these should be separated with whitespace,
                                the list should be a single argument
                                (escape whitespaces if needed).
  --for-commercial-use          Answer in advance that the data is for commercial
  --for-non-commercial-use      or non-commercial use, instead of being asked
                                (for example when stdin is not a terminal).

  -h, --help                    Print this help message and exit.
EOH
)

# Parse arguments

while [[ $# -gt 0 ]]
do
	case "$1" in
		indexed | replica | sample )
			if [[ -n $TARGET ]]
			then
				echo >&2 "$SCRIPT_NAME: only one target argument can be given"
				echo >&2 "Try '$SCRIPT_NAME --help' for usage."
				exit 64 # EX_USAGE
			fi
			TARGET=$1
			;;
		--base-download-url )
			shift
			BASE_DOWNLOAD_URL="${1%/data/fullexport/}"
			if ! [[ $BASE_DOWNLOAD_URL =~ ^(ftp|https?):// ]]
			then
				echo >&2 "$SCRIPT_NAME: --base-download-url must begin with ftp://, http:// or https://"
				exit 64 # EX_USAGE
			fi
			;;
		--base-ftp-url )
			shift
			echo >&2 "Warning: --base-ftp-url is deprecated and will be removed in a future release"
			BASE_FTP_URL="$1"
			if ! [[ $BASE_FTP_URL =~ ^ftp:// ]]
			then
				BASE_FTP_URL="ftp://$BASE_FTP_URL"
			fi
			;;
		--wget-options )
			shift
			IFS=' ' read -r -a WGET_OPTIONS <<< "$1"
			WGET_CMD+=("${WGET_OPTIONS[@]}")
			unset WGET_OPTIONS
			;;
		--for-commercial-use | --for-non-commercial-use )
			if [[ -n $DATA_USE && $DATA_USE != "${1#--for-}" ]]
			then
				echo >&2 "$SCRIPT_NAME: --for-commercial-use and --for-non-commercial-use cannot be combined"
				echo >&2 "Try '$SCRIPT_NAME --help' for usage."
				exit 64 # EX_USAGE
			fi
			DATA_USE="${1#--for-}"
			;;
		-h | --help )
			echo "$HELP"
			exit 0 # EX_OK
			;;
		-* )
			echo >&2 "$SCRIPT_NAME: unrecognized option '$1'"
			echo >&2 "Try '$SCRIPT_NAME --help' for usage."
			exit 64 # EX_USAGE
			;;
		* )
			echo >&2 "$SCRIPT_NAME: unrecognized argument '$1'"
			echo >&2 "Try '$SCRIPT_NAME --help' for usage."
			exit 64 # EX_USAGE
			;;
	esac
	shift
done

if [[ -z $TARGET ]]
then
	echo >&2 "$SCRIPT_NAME: no dump type has been specified"
	echo >&2 "Try '$SCRIPT_NAME --help' for usage."
	exit 64 # EX_USAGE
fi

# Show information about signing up for data use

if [[ $TARGET != sample &&
	! -a "$DB_DUMP_DIR/.for-commercial-use" &&
	! -a  "$DB_DUMP_DIR/.for-non-commercial-use" &&
	! -a "$SEARCH_DUMP_DIR/.for-commercial-use" &&
	! -a  "$SEARCH_DUMP_DIR/.for-non-commercial-use"
]]
then
	if [[ -z $DATA_USE ]]
	then
		# Under `set -e`, a `read` that hits end of input (stdin closed or not a
		# terminal, as with cron, CI or `docker compose run` without -i) would exit
		# the script silently, so say why and how to answer without a prompt.
		no_reply() {
			echo >&2
			echo >&2 "$SCRIPT_NAME: no answer to whether the data is for commercial use (stdin is closed or is not a terminal, so the question could not be asked)."
			echo >&2 "Run it again with --for-non-commercial-use or --for-commercial-use (see https://metabrainz.org/supporters/account-type), for example:"
			echo >&2 "  $SCRIPT_NAME --for-non-commercial-use $TARGET"
			exit 1
		}
		prompt=$(cat <<-EOQ
			The data you are about to download is provided by the MetaBrainz Foundation.
			Are you planning to use this data for commercial or business purposes?
			(y/n)
		EOQ
		)
		read -e -p "$prompt " -r || no_reply
		while [[ ! ${REPLY:0:1} =~ [YNyn] ]]
		do
			read -e -p "Invalid reply. Yes or no? " -r || no_reply
		done
		echo
		if [[ ${REPLY:0:1} =~ [Yy] ]]
		then
			DATA_USE=commercial-use
		else
			DATA_USE=non-commercial-use
		fi
		ASKED=1
	fi
	if [[ $DATA_USE == commercial-use ]]
	then
		message=$(cat <<-EOQ
			The MetaBrainz Foundation is supported by commercial users of our data and
			through end-user donations. If you are using our data in a commercial context,
			we require you to support MetaBrainz financially in order for us ensure the
			availability of these datasets in the future.
			
			Please sign up at https://metabrainz.org/supporters/account-type
		EOQ
		)
	else
		message=$(cat <<-EOQ
			Could you please sign up at https://metabrainz.org/supporters/account-type
			(for free!) so that we may better understand how our data is being used?
			
			We also encourage our non-commercial users who can afford it to make a donation
			to the MetaBrainz Foundation so that we may continue our mission:
			https://metabrainz.org/donate
		EOQ
		)
	fi
	if [[ -n ${ASKED:-} ]]
	then
		read -e -N 1 -p "$message"$'\n\n[Press any key when OK]' -r -s || true # the question is answered; no key to read is fine
		echo OK
	else
		echo "$message"
		echo
	fi
	touch "$DB_DUMP_DIR/.for-$DATA_USE"
fi

# Keep support for (deprecated) FTP option (which still takes precedence)

BASE_DOWNLOAD_URL="${BASE_FTP_URL:-$BASE_DOWNLOAD_URL}"

# Prepare to fetch database dump

echo "$(date): Fetching database dump..."

PREVIOUS_DUMP_TIMESTAMP=''
if [[ -a "$DB_DUMP_DIR/LATEST" ]]
then
	PREVIOUS_DUMP_TIMESTAMP=$(<"$DB_DUMP_DIR/LATEST")
	rm -f "$DB_DUMP_DIR/LATEST"
fi
if [[ -a "$DB_DUMP_DIR/LATEST-WITH-SEARCH-INDEXES" ]]
then
	PREVIOUS_DUMP_TIMESTAMP=$(<"$DB_DUMP_DIR/LATEST-WITH-SEARCH-INDEXES")
	rm -f "$DB_DUMP_DIR/LATEST-WITH-SEARCH-INDEXES"
fi

case "$TARGET" in
	indexed | replica )
		DB_DUMP_REMOTE_DIR=data/fullexport
		DB_DUMP_FILES=(
			mbdump.tar.bz2
			mbdump-cdstubs.tar.bz2
			mbdump-cover-art-archive.tar.bz2
			mbdump-event-art-archive.tar.bz2
			mbdump-derived.tar.bz2
			mbdump-stats.tar.bz2
			mbdump-wikidocs.tar.bz2
		)
		;;
	sample )
		DB_DUMP_REMOTE_DIR=data/sample
		DB_DUMP_FILES=(
			mbdump-sample.tar.xz
		)
		;;
esac

if [[ $TARGET == indexed ]]
then
	# Find latest database dump corresponding to search indexes

	SEARCH_DUMP_TIMESTAMP=$(
		"${WGET_CMD[@]}" -q -O - \
			"${BASE_DOWNLOAD_URL}/data/solr-backups/LATEST"
	)
	SEARCH_DUMP_DAY="${SEARCH_DUMP_TIMESTAMP/-*}"
	rm -f "$DB_DUMP_DIR/index.html"
	"${WGET_CMD[@]}" --force-html -O "$DB_DUMP_DIR/index.html" -P "$DB_DUMP_DIR" \
		"${BASE_DOWNLOAD_URL}/$DB_DUMP_REMOTE_DIR/"
	cat "$DB_DUMP_DIR/index.html"
	DUMP_TIMESTAMP=$(
		sed -n "s#.*href=\"[^\"]*\\($SEARCH_DUMP_DAY-[0-9]*\\).*#\\1#p" \
			"$DB_DUMP_DIR/index.html" | head -1
	)
	rm -f "$DB_DUMP_DIR/index.html"
	echo "$DUMP_TIMESTAMP" >> "$DB_DUMP_DIR/LATEST-WITH-SEARCH-INDEXES"
else
	# Just find latest database dump

	"${WGET_CMD[@]}" -nd -nH -P "$DB_DUMP_DIR" \
		"${BASE_DOWNLOAD_URL}/$DB_DUMP_REMOTE_DIR/LATEST"
	DUMP_TIMESTAMP=$(<"$DB_DUMP_DIR/LATEST")
fi

# Remove previously downloaded files if obsolete

if [[ $PREVIOUS_DUMP_TIMESTAMP != "$DUMP_TIMESTAMP" ]]
then
	find "$DB_DUMP_DIR" \
		! -path "$DB_DUMP_DIR" \
		! -path "$DB_DUMP_DIR/.for-commercial-use" \
		! -path "$DB_DUMP_DIR/.for-non-commercial-use" \
		! -path "$DB_DUMP_DIR/LATEST" \
		! -path "$DB_DUMP_DIR/LATEST-WITH-SEARCH-INDEXES" \
		-delete
fi

# Actually fetch database dump

if [[ $TARGET =~ ^(indexed|replica)$ ]]
then
	for F in MD5SUMS "${DB_DUMP_FILES[@]}"
	do
		"${WGET_CMD[@]}" -c -P "$DB_DUMP_DIR" \
			"${BASE_DOWNLOAD_URL}/$DB_DUMP_REMOTE_DIR/$DUMP_TIMESTAMP/$F"
	done
	echo "$(date): Checking MD5 sums..."
	cd "$DB_DUMP_DIR"
	for F in "${DB_DUMP_FILES[@]}"
	do
		echo -n "$F: "
		MD5SUM=$(md5sum -b "$F")
		if grep -Fqx "$MD5SUM" MD5SUMS
		then
			echo OK
		else
			echo FAILED
			echo >&2 "$0: unmatched MD5 checksum: $MD5SUM *$F"
			exit 70 # EX_SOFTWARE
		fi
	done
	cd - >/dev/null
elif [[ $TARGET == sample ]]
then
	for F in "${DB_DUMP_FILES[@]}"
	do
		"${WGET_CMD[@]}" -c -P "$DB_DUMP_DIR" \
			"${BASE_DOWNLOAD_URL}/$DB_DUMP_REMOTE_DIR/$DUMP_TIMESTAMP/$F"
	done
fi

echo "$(date): Done fetching dump files."
# vi: set noexpandtab softtabstop=0:
