public class Main {
    void test() {
        ArgRule[] rules = new ArgRule[] {
            new ArgRule("-opt1",
                        new Handler() {
                            public void handle(Iterator it) {
                                String value = it.get();
                                process(value);
                            }
                        }
            ),
            new ArgRule("-opt2",
                        new Handler() {
                            public void handle(Iterator it) {
                                String value = it.get();
                                process(value);
                            }
                        }
            )
        };
    }
}
