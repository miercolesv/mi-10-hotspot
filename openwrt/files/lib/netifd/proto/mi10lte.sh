#!/bin/sh
# netifd protocol "mi10lte": mobile data over the Mi 10's SDX55 modem.
# The session itself is held by mi10-qmi (QMI over QRTR); see
# /usr/libexec/mi10/lte-connect.
#   config interface 'wan'
#           option proto 'mi10lte'
#           option apn ''          # empty: the network's default APN
#           option username ''     # and password, auth (pap|chap|both)

[ -n "$INCLUDE_ONLY" ] || {
	. /lib/functions.sh
	. ../netifd-proto.sh
	init_proto "$@"
}

proto_mi10lte_init_config() {
	no_device=1
	available=1
	proto_config_add_string apn
	proto_config_add_string username
	proto_config_add_string password
	proto_config_add_string auth
	proto_config_add_int mux
}

proto_mi10lte_setup() {
	local interface="$1"
	local apn username password auth mux

	json_get_vars apn username password auth mux
	proto_run_command "$interface" /usr/libexec/mi10/lte-connect \
		"$interface" "${mux:-1}" "$apn" "$username" "$password" "$auth"
}

proto_mi10lte_teardown() {
	proto_kill_command "$1"
}

[ -n "$INCLUDE_ONLY" ] || add_protocol mi10lte
