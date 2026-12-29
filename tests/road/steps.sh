#!/bin/zsh
# Runs steps against the hidden driving game and prints the key events that the game got.
# steps.sh "hold up; wait 0.5" [game seconds] [extra Tayyar options]
B=${ROADTEST_DIR:?the folder with the built roadtest game}; O=$(mktemp -d); T=${TAYYAR:?a test build: TAYYAR_DEV=1 ./build.sh}
$B/roadtest $O/r.json 160 ${2:-6} > $O/id & G=$!
sleep 1.2; read -r _ P _ W < $O/id
$T --steps "$1" --into $P --win $W ${@:3} 2>&1 | grep -v "app index"
sleep ${AFTER:-0.4}; kill $G 2>/dev/null; wait $G 2>/dev/null
python3 -I - $O/r.json <<'P'
import json,sys
d=json.load(open(sys.argv[1])); n={123:'left',124:'right',125:'down',126:'up',49:'space',13:'w',0:'a',56:'shift'}
e=d['events']; t=e[0]['t'] if e else 0; rep={}
for x in e:
    if x['again']: rep[x['code']]=rep.get(x['code'],0)+1; continue
    print('  %.2f %s %s'%(x['t']-t,n.get(x['code'],x['code']),'down' if x['down'] else 'UP'))
print('  repeats',{n.get(k,k):v for k,v in rep.items()},'| still down at the end:',d['stillDown'])
P
