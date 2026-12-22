"""Static wiring checks for merged features; Apple UI testing remains necessary."""
from kelvin_state_source import state_source, feature
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
CHAT = (APP / 'KelvinDirectSIWC.swift').read_text()
STATE = state_source()
SHELL = (APP / 'KelvinRoot.swift').read_text()
class UnifiedNavigation(unittest.TestCase):
    def test_document_sheet_blocks_chat_switch_and_composer(self):
        nav = CHAT.split('private var preventsNavigation:',1)[1].split('\n',1)[0]
        self.assertIn('documentRequest != nil',nav)
        self.assertIn('navigationBlocked(preventsNavigation)',CHAT)
        self.assertIn('!state.passChatAtLimit && scenePhase',CHAT)
        self.assertIn('privateIntent == nil && documentRequest == nil',CHAT)
        self.assertIn('navigationBlocked(false); focused = false;',CHAT)
        self.assertIn('stop(); cancelSavingFiles(); documentRequest = nil',CHAT)
        self.assertIn('rootActive ? state.passNavigationRevision : nil',CHAT)
        self.assertIn('proxy.scrollTo(rowID, anchor: .top)',CHAT)
    def test_three_tabs_and_external_viewer(self):
        host = SHELL.split('private func menuButton',1)[0]
        self.assertEqual(host.count('.tabItem {'),3)
        self.assertIn('navigationBlocked: { passNavigationBlocked = $0 }',host)
        self.assertIn('!passNavigationBlocked',host)
        self.assertIn('.fullScreenCover(item: $incomingDocument)',host)
        self.assertIn('KelvinExternalDocumentSheet(state: state, incoming: incoming)',host)
        self.assertIn('private struct KelvinConversationMenu:',SHELL)
        self.assertIn('NavigationOverlay(isPresented: $menu',SHELL)
        self.assertIn('Search discussions',SHELL)
    def test_thread_isolation_and_local_intent_gate(self):
        self.assertIn('conversation: privateChat ? nil : conversation',STATE)
        self.assertIn('separatePrivateThread: false',STATE)
        self.assertIn('func findPassChats(',STATE)
        self.assertIn('passTopicJump = topic.latestAnchor',STATE)
        self.assertNotIn('func newPassChat()',STATE)
if __name__ == '__main__': unittest.main()
