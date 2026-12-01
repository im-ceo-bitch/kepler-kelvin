import base64
import json
import unittest
from mac_gemini_acceptance import iphone_pairing

class PairingTests(unittest.TestCase):
    def test_code_matches_ios_contract(self):
        token='A'*64; pin='a'*64
        code=iphone_pairing('192.168.1.4',61036,token,pin,True,1100)
        self.assertTrue(code.startswith('KLV1.'))
        self.assertEqual(json.loads(base64.b64decode(code[5:])),{'endpoint':'wss://192.168.1.4:61036/live','token':token,'pin':pin,'images':True,'expires':1100})
    def test_invalid_bind(self):
        for host in ('0.0.0.0','127.0.0.1','169.254.1.1','8.8.8.8','172.32.1.1','192.168.01.1'):
            with self.subTest(host=host), self.assertRaises(ValueError):iphone_pairing(host,61036,'A'*64,'a'*64,False,1100)
    def test_invalid_credentials(self):
        for port,token,pin in ((0,'A'*64,'a'*64),(61036,'short','a'*64),(61036,'A'*64,'bad')):
            with self.assertRaises(ValueError):iphone_pairing('192.168.1.4',port,token,pin,False,1100)
