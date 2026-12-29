#!/usr/bin/env python3
"""Builds the one-file Steam Deck installer from ../extension."""
import pathlib, sys
here = pathlib.Path(__file__).resolve().parent
src = here.parent / 'extension'

def block(name, items, depth=0):
    t = '\t' * depth
    out = [f'{t}"{name}"', t + '{']
    for k, v in items:
        out += block(k, v, depth + 1) if isinstance(v, list) else [f'{t}\t"{k}"\t\t"{v}"']
    return out + [t + '}']

def press(binding, label=''):
    return [('activators', [('Full_Press', [('bindings', [('binding', f'{binding}, {label}, ')])])]),
            ('disabled_activators', [])]

key = lambda k, label='': press('key_press ' + k, label)
def group(i, mode, inputs, settings=()):
    g = [('id', i), ('mode', mode), ('name', ''), ('description', ''), ('inputs', inputs)]
    return ('group', g + ([('settings', list(settings))] if settings else []))

NAME = 'Rift Atlas Deck Controls'
FILE = 'riftatlas_deck_controls.vdf'
layout = block('controller_mappings', [
    ('version', 3), ('revision', 1), ('title', NAME),
    ('description', 'D-pad picks a card, A plays it (hold A to choose where), L2+A Auto Pay, Y moves.'),
    ('creator', '0'), ('progenitor', ''), ('url', 'template://' + FILE), ('export_type', 'template'),
    ('controller_type', 'controller_neptune'), ('controller_caps', 23117823),
    ('major_revision', 0), ('minor_revision', 0), ('Timestamp', 0),
    ('actions', [('Default', [('title', 'Default'), ('legacy_set', 1)])]),
    ('action_layers', []),
    group(0, 'four_buttons', [
        ('button_a', key('RETURN', 'Play / confirm')), ('button_b', key('ESCAPE', 'Cancel')),
        ('button_x', key('S', 'Resolve chain')), ('button_y', key('G', 'Move card'))]),
    group(1, 'dpad', [('dpad_north', key('UP_ARROW')), ('dpad_south', key('DOWN_ARROW')),
                      ('dpad_east', key('RIGHT_ARROW')), ('dpad_west', key('LEFT_ARROW'))]),
    group(2, 'absolute_mouse', [('click', press('mouse_button LEFT'))]),
    group(3, 'trigger', [('click', key('F', 'Hold for Auto Pay'))]),
    group(4, 'trigger', [('click', press('mouse_button LEFT', 'Click / drag'))]),
    group(5, 'joystick_move', [('click', key('D', 'Draw'))]),
    group(6, 'joystick_mouse', [('click', press('mouse_button RIGHT', 'Right click'))]),
    group(7, 'switches', [
        ('left_bumper', key('A', 'Approve chain / left battlefield')), ('right_bumper', key('W', 'Pass focus / right battlefield')),
        ('button_back_left', key('R', 'Rewind')), ('button_back_right', key('V', 'Switch seat')),
        ('button_back_left_upper', key('SPACE', 'End turn')),
        ('button_back_right_upper', key('Q', 'Confirm showdown'))]),
    ('preset', [('id', 0), ('name', 'Default'), ('group_source_bindings', [
        ('7', 'switch active'), ('0', 'button_diamond active'), ('1', 'dpad active'),
        ('2', 'right_trackpad active'), ('3', 'left_trigger active'), ('4', 'right_trigger active'),
        ('5', 'joystick active'), ('6', 'right_joystick active')])]),
    ('settings', []),
])

files = {f'extension/{n}': (src / n).read_text() for n in ('manifest.json', 'content.js', 'overlay.css')}
files['layout.vdf'] = '\n'.join(layout) + '\n'
parts = []
for path, text in files.items():
    assert 'RIFTATLAS_EOF' not in text
    parts.append(f'cat > "$DIR/{path}" <<\'RIFTATLAS_EOF\'\n{text.rstrip()}\nRIFTATLAS_EOF')
out = (here / 'install.template.sh').read_text().replace('@@FILES@@', '\n'.join(parts)).replace('@@VDF@@', FILE).replace('@@LAYOUT_NAME@@', NAME)
dest = here.parent / 'install.sh'
dest.write_text(out); dest.chmod(0o755); print(dest, len(out))
