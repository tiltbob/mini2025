# shellcheck shell=sh
# Test-plan parser. A plan is a text file:
#
#   title  Free text shown on screen
#   set    key=value ...          defaults for the configurations that follow
#   config NAME key=value ...     one configuration (one row in the report)
#   include OTHERPLAN             splice another plan in at this point
#
# Keys: modules cycles duration trigger fan fan_pwm hub wait health need_battery
# See docs/plans.md. The parser writes one line per configuration to a list
# file: "<name><TAB><key=value ...>" with defaults already merged in.

PLAN_KEYS=" modules cycles duration trigger fan fan_pwm hub wait health need_battery "
PLAN_DIRS=${PLAN_DIRS:-"$M25_RUN/plans $M25_SHARE/plans"}
PLAN_ERRORS=0

plan_path() {
	for _pd in $PLAN_DIRS; do
		[ -f "$_pd/$1.plan" ] && { printf '%s' "$_pd/$1.plan"; return 0; }
	done
	return 1
}

plan_list() {
	for _pd in $PLAN_DIRS; do
		for _pf in "$_pd"/*.plan; do
			[ -f "$_pf" ] || continue
			_pn=${_pf##*/}; _pn=${_pn%.plan}
			printf '  %-14s %s\n' "$_pn" "$(sed -n 's/^title[[:space:]]*//p' "$_pf" | tr -d '\r' | head -n 1)"
		done
	done | awk '!s[$1]++'
}

cfg_get() { # "<k=v ...>" key [default]  (last assignment wins)
	_r=$(printf '%s\n' $1 | sed -n "s/^$2=//p" | tail -n 1)
	printf '%s' "${_r:-${3:-}}"
}

plan_err() { PLAN_ERRORS=$((PLAN_ERRORS + 1)); echo "plan error: $*" >&2; }

plan_check_kv() { # where, k=v
	_k=${2%%=*}; _v=${2#*=}
	case $2 in *=*) ;; *) plan_err "$1: '$2' is not key=value"; return ;; esac
	case $PLAN_KEYS in *" $_k "*) ;; *) plan_err "$1: unknown key '$_k'"; return ;; esac
	case $_v in *[!A-Za-z0-9_.,+-]*|'') plan_err "$1: bad value for $_k: '$_v'"; return ;; esac
	case $_k in
	cycles|duration|wait|fan_pwm|need_battery) case $_v in *[!0-9]*) plan_err "$1: $_k must be a number" ;; esac ;;
	trigger) case $_v in rtc|lid|power) ;; *) plan_err "$1: trigger must be rtc, lid or power" ;; esac ;;
	fan) case $_v in keep|unloaded|ec|manual) ;; *) plan_err "$1: fan must be keep, unloaded, ec or manual" ;; esac ;;
	hub) case $_v in active|unbound|portoff) ;; *) plan_err "$1: hub must be active, unbound or portoff" ;; esac ;;
	health) case $_v in auto|interactive|off) ;; *) plan_err "$1: health must be auto, interactive or off" ;; esac ;;
	modules)
		for _g in $(printf '%s' "$_v" | tr ',' ' '); do
			case $_g in none|full) continue ;; esac
			grep -q "^${_g#-}[[:space:]]*=" "$GROUPS_CONF" || plan_err "$1: unknown driver group '${_g#-}'"
		done ;;
	esac
}

# plan_parse_file <file> <out list> <depth>
plan_parse_file() {
	_pf_file=$1; _pf_out=$2; _pf_depth=$3
	[ "$_pf_depth" -gt 5 ] && { plan_err "$_pf_file: includes nested too deeply"; return; }
	_pf_tmp="$M25_RUN/plan.$$.$_pf_depth"
	tr -d '\r' < "$_pf_file" > "$_pf_tmp"
	_pf_defaults=""
	_pf_ln=0
	while read -r _kw _rest || [ -n "$_kw" ]; do
		_pf_ln=$((_pf_ln + 1))
		_where="${_pf_file##*/}:$_pf_ln"
		case $_kw in
		''|'#'*) ;;
		title) ;;
		set)
			for _kv in $_rest; do plan_check_kv "$_where" "$_kv"; done
			_pf_defaults="$_pf_defaults $_rest" ;;
		config)
			_name=${_rest%% *}
			_kvs=${_rest#"$_name"}
			case $_name in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9_+.-]*) plan_err "$_where: bad configuration name '$_name'"; continue ;; esac
			for _kv in $_kvs; do plan_check_kv "$_where" "$_kv"; done
			if cut -f1 "$_pf_out" 2>/dev/null | grep -qxF "$_name"; then plan_err "$_where: configuration '$_name' defined twice"; continue; fi
			printf '%s\t%s\n' "$_name" "$(echo $_pf_defaults $_kvs)" >> "$_pf_out" ;;
		include)
			_inc=$(plan_path "$_rest") || { plan_err "$_where: included plan '$_rest' not found"; continue; }
			# save our state across the recursion (ash has no local in POSIX sh)
			eval "_sv_file_$_pf_depth=\$_pf_file; _sv_def_$_pf_depth=\$_pf_defaults; _sv_ln_$_pf_depth=\$_pf_ln"
			plan_parse_file "$_inc" "$_pf_out" $((_pf_depth + 1))
			_pf_depth=$((_pf_depth - 1))
			eval "_pf_file=\$_sv_file_$_pf_depth; _pf_defaults=\$_sv_def_$_pf_depth; _pf_ln=\$_sv_ln_$_pf_depth"
			_pf_tmp="$M25_RUN/plan.$$.$_pf_depth" ;;
		*) plan_err "$_where: unknown keyword '$_kw'" ;;
		esac
	done < "$_pf_tmp"
	rm -f "$M25_RUN/plan.$$.$_pf_depth"
}

# plan_parse "<name[,name...]>" <out list> ; returns 1 on any error
plan_parse() {
	PLAN_ERRORS=0
	: > "$2"
	for _p in $(printf '%s' "$1" | tr ',+' '  '); do
		_f=$(plan_path "$_p") || { plan_err "plan '$_p' not found"; continue; }
		plan_parse_file "$_f" "$2" 0
	done
	[ -s "$2" ] || plan_err "plan '$1' contains no configurations"
	[ "$PLAN_ERRORS" = 0 ]
}
