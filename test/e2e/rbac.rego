package app.rbac

import rego.v1

default allow := false

allow if {
	"admin" in data.users[input.user].roles
}

allow if {
	user := data.users[input.user]
	user.location.country == "US"
	some role in user.roles
	some permission in data.role_permissions[role]
	input.action == permission.action
	input.type == permission.type
}
