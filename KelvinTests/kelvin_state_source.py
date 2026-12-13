"""Read the actual feature extensions, without synthesizing or changing their bodies."""
from pathlib import Path
APP = Path(__file__).resolve().parents[1] / 'Kelvin/App'
FEATURES = ('PassHistory', 'Conversations', 'Security', 'Lifecycle', 'Cloud',
            'Memory', 'Intelligence', 'Vault', 'Documents', 'Transfer', 'PrivateFiles')

def feature(name):
    return (APP / ('KelvinState' + name + '.swift')).read_text()

def state_source():
    return '\n'.join([(APP/'KelvinState.swift').read_text(), *(feature(name) for name in FEATURES)])
