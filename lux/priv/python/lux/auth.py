from siwe import SiweMessage, ValidationError
from web3 import Web3
from eth_account.messages import encode_defunct

class Web3Auth:
    @staticmethod
    def verify_siwe(message: str, signature: str) -> dict:
        """
        Verifies a SIWE message and signature.
        Returns a dictionary with success status and message data or error.
        """
        try:
            siwe_message = SiweMessage.from_message(message)
            siwe_message.verify(signature)
            return {
                "success": True,
                "address": siwe_message.address,
                "chain_id": siwe_message.chain_id,
                "nonce": siwe_message.nonce,
                "issued_at": siwe_message.issued_at,
                "expiration_time": siwe_message.expiration_time
            }
        except ValidationError as e:
            return {"success": False, "error": str(e)}
        except Exception as e:
            return {"success": False, "error": f"Unexpected error: {str(e)}"}

    @staticmethod
    def verify_token_gate(rpc_url: str, address: str, contract_address: str, min_balance: int = 1, token_type: str = "ERC20") -> dict:
        """
        Checks if an address meets a token-gating requirement.
        """
        try:
            w3 = Web3(Web3.HTTPProvider(rpc_url))
            if token_type == "ERC20":
                abi = [{"constant": True, "inputs": [{"name": "_owner", "type": "address"}], "name": "balanceOf", "outputs": [{"name": "balance", "type": "uint256"}], "type": "function"}]
                contract = w3.eth.contract(address=Web3.to_checksum_address(contract_address), abi=abi)
                balance = contract.functions.balanceOf(Web3.to_checksum_address(address)).call()
                return {"success": balance >= min_balance, "balance": balance}
            elif token_type == "ERC721":
                abi = [{"constant": True, "inputs": [{"name": "_owner", "type": "address"}], "name": "balanceOf", "outputs": [{"name": "balance", "type": "uint256"}], "type": "function"}]
                contract = w3.eth.contract(address=Web3.to_checksum_address(contract_address), abi=abi)
                balance = contract.functions.balanceOf(Web3.to_checksum_address(address)).call()
                return {"success": balance >= min_balance, "balance": balance}
            else:
                return {"success": False, "error": f"Unsupported token type: {token_type}"}
        except Exception as e:
            return {"success": False, "error": str(e)}

    @staticmethod
    def verify_eip1271(rpc_url: str, address: str, message: str, signature: str) -> dict:
        """
        Verifies a signature for a smart contract wallet using EIP-1271.
        """
        try:
            w3 = Web3(Web3.HTTPProvider(rpc_url))
            abi = [{
                "constant": True,
                "inputs": [
                    {"name": "_hash", "type": "bytes32"},
                    {"name": "_signature", "type": "bytes"}
                ],
                "name": "isValidSignature",
                "outputs": [{"name": "magicValue", "type": "bytes4"}],
                "type": "function"
            }]
            
            message_hash = encode_defunct(text=message).hash
            contract = w3.eth.contract(address=Web3.to_checksum_address(address), abi=abi)
            magic_value = contract.functions.isValidSignature(message_hash, bytes.fromhex(signature.replace('0x', ''))).call()
            
            return {"success": magic_value.hex() == "1626ba7e"}
        except Exception as e:
            return {"success": False, "error": str(e)}