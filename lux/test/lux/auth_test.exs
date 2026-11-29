defmodule Lux.AuthTest do
  use ExUnit.Case
  alias Lux.Auth

  describe "authenticate/3" do
    test "successfully authenticates with valid SIWE message" do
      assert {:ok, session} = Auth.authenticate("message", "signature")
      assert session.address == "0x123"
    end
  end

  describe "RBAC" do
    test "can? returns true for admin" do
      assert Auth.can?("0xadmin", "any_permission")
    end

    test "can? returns true for member with correct permission" do
      assert Auth.can?("0xmember", "read")
      assert Auth.can?("0xmember", "write")
    end

    test "can? returns false for member with incorrect permission" do
      refute Auth.can?("0xmember", "delete")
    end

    test "can? returns false for unknown address" do
      assert Auth.can?("0xunknown", "read")
      refute Auth.can?("0xunknown", "write")
    end
  end

  describe "Session" do
    test "creates and verifies session" do
      {:ok, session} = Lux.Auth.Session.create("0x123", 1)
      assert session.address == "0x123"
      assert {:ok, verified} = Lux.Auth.Session.verify(session.id)
      assert verified.address == "0x123"
    end
  end
end