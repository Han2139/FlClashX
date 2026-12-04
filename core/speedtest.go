package core

import (
	"encoding/json"

	"core/toolbox"
)

func handleStartSpeedTest(params json.RawMessage) (json.RawMessage, error) {
	result := toolbox.HandleStartSpeedTest(string(params))
	return json.RawMessage(result), nil
}

func handleProbeSpeedTest(params json.RawMessage) (json.RawMessage, error) {
	result := toolbox.HandleProbeSpeedTest(string(params))
	return json.RawMessage(result), nil
}

func handleSpeedTestServers(params json.RawMessage) (json.RawMessage, error) {
	result := toolbox.HandleSpeedTestServers(string(params))
	return json.RawMessage(result), nil
}

func handleCancelSpeedTest() bool {
	return toolbox.HandleCancelSpeedTest()
}
