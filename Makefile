.PHONY: test integration compile clean

test:
	emacs --batch -L . -l tests/emacs-anki-test.el \
		-f ert-run-tests-batch-and-exit
	emacs --batch -L . -l tests/check.el

integration:
	tests/integration.sh

compile:
	emacs --batch -L . \
		--eval '(setq byte-compile-error-on-warn t)' \
		-f batch-byte-compile emacs-anki.el
	rm -f emacs-anki.elc

clean:
	rm -f emacs-anki.elc
