defmodule Lux.Auth.RBAC do
  @moduledoc """
  Role-Based Access Control and Permission Management.
  """

  defmodule Role do
    defstruct [:id, :name, :permissions]
  end

  @roles %{
    "admin" => %Role{id: "admin", name: "Administrator", permissions: [:*]},
    "member" => %Role{id: "member", name: "Member", permissions: ["read", "write"]},
    "viewer" => %Role{id: "viewer", name: "Viewer", permissions: ["read"]}
  }

  @user_roles %{
    "0xadmin" => ["admin"],
    "0xmember" => ["member"]
  }

  def can?(address, permission, _context \\ %{}) do
    roles = get_user_roles(address)
    
    Enum.any?(roles, fn role_id ->
      role = Map.get(@roles, role_id)
      role && (Enum.member?(role.permissions, :*) || Enum.member?(role.permissions, permission))
    end)
  end

  def get_user_roles(address) do
    Map.get(@user_roles, address, ["viewer"])
  end

  def assign_role(address, role_id) do
    {:ok, address, role_id}
  end
end