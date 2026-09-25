LDLIBS=-ldevmapper
all: tp2prov tp2prov_opt

install: tp2prov tp2prov_opt
	install -o root -g root -m 4755 tp2prov /usr/local/bin/tp2prov
	install -o root -g root -m 4755 tp2prov_opt /usr/local/bin/tp2prov_opt

clean:
	${RM} *.o tp2prov tp2prov_opt
