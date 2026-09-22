LDLIBS=-ldevmapper
all: tp2prov

install: tp2prov
	install -o root -g root -m 4755 tp2prov /usr/local/bin/tp2prov

clean:
	${RM} *.o tp2prov
