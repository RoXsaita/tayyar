#!/bin/zsh
# The model drives the hidden game. drive.sh SPEED SECONDS  -> share of the time on the road
B=${ROADTEST_DIR:?the folder with the built roadtest game}; O=$(mktemp -d); T=${TAYYAR:?a test build: TAYYAR_DEV=1 ./build.sh}
$B/roadtest $O/r.json $1 $2 > $O/id & G=$!
sleep 1.2; read -r _ P _ W < $O/id
$T --run "${3:-Drive the car. Hold the gas and stay on the road until the time is over}" --into $P --win $W --name "Road Test" --shot 900x640 --no-early > $O/log 2>&1 & M=$!
for i in {1..$(($2+25))}; do kill -0 $G 2>/dev/null || break; sleep 1; done; kill $G 2>/dev/null; wait $G; kill $M 2>/dev/null; wait $M 2>/dev/null
[[ -n "$V" ]] && cut -c1-170 $O/log
grep -q "Hold" $O/log || cut -c1-200 $O/log
python3 -I - $O/r.json $O/log $1 <<'P'
import json,sys,re
d=json.load(open(sys.argv[1])); L=open(sys.argv[2]).read(); n=len(re.findall(r'round \d',L)); c=sum(float(x) for x in re.findall(r'out=\d+ \$([\d.]+)',L)); r=[float(x) for x in re.findall(r'round ([\d.]+)s',L)]
t=d['onRoad']+d['offRoad']
print('speed %s: on the road %.0f%% of %.0f s, distance %.0f, %d rounds, mean round %.1f s, $%.3f, still down %s'%(sys.argv[3],100*d['onRoad']/max(.1,t),t,d['distance'],n,sum(r)/max(1,len(r)),c,d['stillDown']))
P
