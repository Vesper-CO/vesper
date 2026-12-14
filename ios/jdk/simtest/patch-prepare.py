"""Applies only prepare.py's "horizon-prepare on iOS" step (5) to a Horizon checkout, for the simulator check.
    python3 patch-prepare.py   (from the checkout)"""
import os
here = os.path.dirname(os.path.abspath(__file__))
path = os.path.join(here, '..', '..', 'horizon', 'prepare.py')
src = open(path, encoding='utf-8').read()
g = {'__file__': path, '__name__': 'prepare'}
exec(src[:src.index('# ---------- 1.')], g)
exec(src[src.index('# ---------- 5.'):], g)
