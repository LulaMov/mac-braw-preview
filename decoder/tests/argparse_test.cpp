#include "argparse.h"

#include <iostream>
#include <string>
#include <vector>

int main(int argc, char* argv[])
{
	if (argc >= 2 && std::string(argv[1]) == "--test-zero-argc") {
		char* emptyArgv[] = {nullptr};
		ArgParse parser(0, emptyArgv);
		std::string scale = "1";
		parser.addArg({'s', "scale", "Scale factor"}, &scale, {"1", "2", "4", "8"});
		parser.parse();
		return 0;
	}

	ArgParse parser(argc, argv);
	std::string scale = "1";
	std::string out = "0";
	bool info = false;
	parser.addArg({'s', "scale", "Scale factor"}, &scale, {"1", "2", "4", "8"});
	parser.addArg({'o', "out", "End frame"}, &out);
	parser.addArg({'n', "info", "Print info"}, &info);
	parser.parse();

	std::vector<std::string> remaining = parser.getArgsRemaining();
	std::cout << "scale=" << scale << ";out=" << out << ";info=" << (info ? 1 : 0)
		<< ";files=" << remaining.size();
	if (!remaining.empty()) {
		std::cout << ";file0=" << remaining[0];
	}
	std::cout << std::endl;
	return 0;
}
