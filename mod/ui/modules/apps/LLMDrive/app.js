angular.module('beamng.apps')
.directive('llmdrive', [function () {
  return {
    template:
      '<div class="llmdrive-app">' +
        '<link type="text/css" rel="stylesheet" href="/ui/modules/apps/LLMDrive/app.css">' +
        '<div class="llmdrive-head">' +
          '<span class="llmdrive-title">LLM Drive</span>' +
          '<span class="llmdrive-dot" ng-class="dotClass"></span>' +
          '<span class="llmdrive-status">{{ status }}</span>' +
        '</div>' +
        '<div class="llmdrive-message" title="{{ message }}">{{ message }}</div>' +
        '<div class="llmdrive-buttons">' +
          '<button ng-repeat="d in drivers" class="llmdrive-btn" ng-class="{active: want === d.name}" ' +
            'ng-disabled="!serviceAlive || (want && want !== d.name)" ng-click="start(d.name)">{{ d.label }}</button>' +
          '<button class="llmdrive-btn stop" ng-disabled="!want && !driving" ng-click="stop()">Stop</button>' +
        '</div>' +
        '<div class="llmdrive-speedrow">' +
          '<span>Target</span>' +
          '<input type="range" min="10" max="120" step="5" ng-model="sliderTarget" ng-change="setTarget(sliderTarget)">' +
          '<input class="llmdrive-number" type="number" min="5" max="400" step="1" ng-model="typedTarget" ' +
            'ng-focus="typing = true" ng-blur="typing = false; setTarget(typedTarget)" ' +
            'ng-keyup="$event.keyCode === 13 && $event.target.blur()" title="Type any speed up to 400 km/h">' +
          '<span>km/h</span>' +
        '</div>' +
        '<div class="llmdrive-speedrow">' +
          '<span>Aggression</span>' +
          '<input type="range" min="0" max="1" step="0.05" ng-model="aggression" ng-change="setAggression()">' +
          '<span class="llmdrive-target">{{ aggression | number:2 }}</span>' +
        '</div>' +
        '<div class="llmdrive-speedrow">' +
          '<span>Road pull</span>' +
          '<input type="range" min="0" max="4" step="0.1" ng-model="roadInfluence" ng-change="setRoadInfluence()">' +
          '<span class="llmdrive-target">{{ roadInfluence | number:1 }}x</span>' +
        '</div>' +
        '<div class="llmdrive-foot">' +
          '<button class="llmdrive-btn small" ng-class="{active: debugDraw}" ng-click="toggleRays()">Rays</button>' +
          '<span class="llmdrive-speed">{{ speed }} km/h</span>' +
        '</div>' +
      '</div>',
    replace: true,
    link: function ($scope) {
      var POLL_MS = 500
      var DEFAULT_DRIVERS = [{ name: 'fly', label: 'Fly brain' }, { name: 'llm', label: 'LLM' }]

      $scope.drivers = DEFAULT_DRIVERS
      $scope.status = 'connecting'
      $scope.message = ''
      $scope.dotClass = 'off'
      $scope.speed = 0
      var SLIDER_MAX = 120
      $scope.sliderTarget = 60
      $scope.typedTarget = 60
      $scope.typing = false
      $scope.aggression = 0.3
      $scope.roadInfluence = 1
      var targetTouchedAt = 0

      function apply(state) {
        if (!state) return
        $scope.$evalAsync(function () {
          $scope.want = state.want || null
          $scope.serviceAlive = !!state.serviceAlive
          $scope.driving = !!state.driving
          $scope.debugDraw = !!state.debugDraw
          $scope.speed = state.speedKmh || 0
          // leave the slider alone while it is being dragged
          if (Date.now() - targetTouchedAt > 1500 && state.targetSpeedKmh) {
            showTarget(Math.round(state.targetSpeedKmh))
            $scope.aggression = state.aggression || 0
            $scope.roadInfluence = state.roadInfluence == null ? 1 : state.roadInfluence
          }
          var car = state.vehicle ? state.vehicle + (state.playerInIt ? '' : ' (other car)') + ': ' : ''

          var names = Object.keys(state.drivers || {})
          if (names.length) {
            $scope.drivers = names.sort().map(function (name) { return { name: name, label: state.drivers[name] } })
          }

          if (!state.serviceAlive) {
            // a driver started by hand still shows up as driving
            $scope.status = state.driving ? 'driving' : 'service not running'
            $scope.message = state.driving ? 'A driver started outside the app has the car.' : 'Start it: python agent\\service.py'
            $scope.dotClass = state.driving ? 'on' : 'off'
          } else if (state.driving) {
            $scope.status = state.want ? 'driving' : 'stopping'
            $scope.message = car + (state.message || '')
            $scope.dotClass = 'on'
          } else if (state.want) {
            $scope.status = 'starting'
            $scope.message = state.message || 'loading the driver'
            $scope.dotClass = 'wait'
          } else {
            $scope.status = 'ready'
            $scope.message = state.message || 'Pick a driver.'
            $scope.dotClass = 'idle'
          }
        })
      }

      function poll() {
        bngApi.engineLua('extensions.llmdrive and extensions.llmdrive.driverState()', apply)
      }

      $scope.start = function (name) {
        bngApi.engineLua('extensions.llmdrive.startDriver(' + JSON.stringify(name) + ')')
        poll()
      }
      $scope.stop = function () {
        bngApi.engineLua('extensions.llmdrive.stopDriver()')
        poll()
      }
      // The slider covers 10-120; the box takes anything up to 400. A custom speed above 120 shows as
      // the slider at its maximum, which is why the two do not share one model.
      function showTarget(value) {
        $scope.sliderTarget = Math.min(value, SLIDER_MAX)
        if (!$scope.typing) $scope.typedTarget = value
      }
      $scope.setTarget = function (raw) {
        var value = Number(raw)
        if (raw === null || raw === '' || !isFinite(value) || value <= 0) return // cleared or half-typed box
        value = Math.min(400, Math.max(5, Math.round(value)))
        targetTouchedAt = Date.now()
        showTarget(value)
        bngApi.engineLua('extensions.llmdrive.setConfig({targetSpeedKmh = ' + value + '})')
      }
      $scope.setAggression = function () {
        targetTouchedAt = Date.now()
        bngApi.engineLua('extensions.llmdrive.setConfig({aggression = ' + Number($scope.aggression) + '})')
      }
      $scope.setRoadInfluence = function () {
        targetTouchedAt = Date.now()
        bngApi.engineLua('extensions.llmdrive.setConfig({roadInfluence = ' + Number($scope.roadInfluence) + '})')
      }
      $scope.toggleRays = function () {
        bngApi.engineLua('extensions.llmdrive.setConfig({debugDraw = ' + (!$scope.debugDraw) + '})')
        poll()
      }

      var timer = setInterval(poll, POLL_MS)
      poll()
      $scope.$on('$destroy', function () { clearInterval(timer) })
    }
  }
}])
