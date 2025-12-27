import sys

for access in ['Public', 'Private', 'Default', 'Protected']:
    for static in ['', ]:#'Static']:
        for abstract in ['', 'Abstract']:
            #for sync in ['', 'Synchronized']:
            print(access + static + abstract + sys.argv[1] + ",")
