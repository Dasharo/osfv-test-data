all: hello-dasharo.efi

.SILENT: help

help:
	echo "Supported targets:"
	echo " (none) or all - build hello_dasharo.efi"
	echo " keys - regenerate keys, certificates and the timestamped image in signing/"
	echo " sign - sign hello_dasharo.efi with the committed keys and certificates"
	echo " dist - re-creates dist (distribution) directory"
	echo " clean - remove *.o & .efi from this directory"

CC = x86_64-w64-mingw32-gcc \
	-Wl,--subsystem,10 \
	-Wl,--no-insert-timestamp \
	-e efi_main

CFLAGS = \
	-Wall -Wextra -Wpedantic \
	-mno-red-zone \
	-ffreestanding -nostdlib

hello-dasharo.efi: hello-dasharo.c
	$(CC) $(CFLAGS) -o $@ $<

keys: hello-dasharo.efi
	cd signing; ./keygen.sh
	rm -f signing/hello-dasharo-signed-ts.efi
	osslsigncode sign -h sha256 \
		-key signing/private-key-ts.pem -certs signing/cert_ts.pem \
		-TSA-certs signing/cert_tsa.pem -TSA-key signing/private-key-tsa.pem \
		-TSA-time $$(cat signing/ts_sign_time.txt) \
		-in $< -out signing/hello-dasharo-signed-ts.efi

SIGN_TIME = $$(date -u -d @$$(cat signing/ts_sign_time.txt) '+%Y-%m-%d %H:%M:%S')
SBSIGN = TZ=UTC faketime -f "$(SIGN_TIME)" sbsign

sign: hello-dasharo.efi
	$(SBSIGN) --key signing/private-key-good.pem --cert signing/cert_good.pem \
	--output hello-dasharo-signed-good.efi $<
	$(SBSIGN) --key signing/private-key-bad.pem --cert signing/cert_bad.pem \
	--output hello-dasharo-signed-bad.efi $<
	$(SBSIGN) --key signing/private-key-expired.pem --cert signing/cert_expired.pem \
	--output hello-dasharo-signed-expired.efi $<
	$(SBSIGN) --key signing/private-key-leaf.pem \
		   --cert signing/cert_leaf.pem \
		   --addcert signing/cert_intermediate.pem \
		   --output hello-dasharo-signed-intermediate.efi $<
	$(SBSIGN) --key signing/private-key-ts.pem --cert signing/cert_ts.pem \
	--output hello-dasharo-signed-no-ts.efi $<

dist: sign
	rm -rf $@
	mkdir $@
	cp hello-dasharo.efi ./$@/
	cp hello-dasharo-signed-good.efi ./$@/
	cp hello-dasharo-signed-bad.efi ./$@/
	cp hello-dasharo-signed-expired.efi ./$@/
	cp hello-dasharo-signed-intermediate.efi ./$@/
	cp ./signing/hello-dasharo-signed-ts.efi ./$@/
	cp hello-dasharo-signed-no-ts.efi ./$@/
	cp ./signing/cert_good.der ./$@/
	cp ./signing/cert_expired.der ./$@/
	cp ./signing/cert_root_ca.der ./$@/
	cp ./signing/cert_ts.der ./$@/
	cp ./signing/cert_tsa.der ./$@/
	cp hello-dasharo.efi ./$@/cert_fake.der

clean:
	rm -rf *.o
	rm -rf *~
	rm -rf *.efi
