import pytest
from lux.auth import Web3Auth
from eth_account import Account
from siwe import SiweMessage
from eth_account.messages import encode_defunct

def test_verify_siwe_success():
    account = Account.create()
    address = account.address
    
    siwe_msg = SiweMessage(
        domain="localhost",
        address=address,
        statement="Sign in with Ethereum to Lux",
        uri="http://localhost",
        version="1",
        chain_id=1,
        nonce="12345678"
    )
    message = siwe_msg.prepare_message()
    
    encoded_msg = encode_defunct(text=message)
    signature = account.sign_message(encoded_msg).signature.hex()
    
    result = Web3Auth.verify_siwe(message, signature)
    assert result["success"] is True, f"Verification failed: {result.get('error')}"
    assert result["address"] == address

def test_verify_siwe_invalid_signature():
    account = Account.create()
    other_account = Account.create()
    
    siwe_msg = SiweMessage(
        domain="localhost",
        address=account.address,
        statement="Sign in with Ethereum to Lux",
        uri="http://localhost",
        version="1",
        chain_id=1,
        nonce="12345678"
    )
    message = siwe_msg.prepare_message()
    
    encoded_msg = encode_defunct(text=message)
    signature = other_account.sign_message(encoded_msg).signature.hex()
    
    result = Web3Auth.verify_siwe(message, signature)
    assert result["success"] is False

def test_verify_eip1271_placeholder():
    result = Web3Auth.verify_eip1271("http://localhost:8545", "0x0000000000000000000000000000000000000000", "message", "0x1234")
    assert result["success"] is False